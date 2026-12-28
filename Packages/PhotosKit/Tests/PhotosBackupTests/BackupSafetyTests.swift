// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Photos
import Testing

@testable import PhotosBackup
@testable import PhotosModel
@testable import PhotosNetworking
@testable import PhotosStore

// Round 13: what must be true before a photo counts as backed up, and before it may be removed from a device or a card.

// MARK: - Whose storage

extension BackupEngineTests {
    func onServer(_ resource: BackupResource, path: String, mountType: String, id: Int64 = 50) -> RemoteCandidate {
        RemoteCandidate(
            fileId: id, path: path, kind: .image, size: resource.byteSize ?? 0, capturedAt: resource.createdAt,
            modifiedAt: resource.createdAt, mountType: mountType)
    }

    @Test(arguments: ["shared", "group", "external"])
    func aCopyInSomebodyElsesStorageIsNoBackup(mountType: String) async throws {
        addPhotos(["0001"])
        let photo = resource("0001")
        remote.state.withLock { $0.files = [onServer(photo, path: "/Holiday/IMG_0001.heic", mountType: mountType)] }
        await engine.run(settings)
        #expect(remote.uploads == ["IMG_0001.heic"])
        #expect(try await entry("0001")?.state == BackupItemState.uploaded.rawValue)
        #expect(status.matched == 0)
    }

    @Test func aCopyInTheUsersOwnStorageStillIsOne() async throws {
        addPhotos(["0001"])
        remote.state.withLock { $0.files = [onServer(resource("0001"), path: "/Holiday/IMG_0001.heic", mountType: "")] }
        await engine.run(settings)
        #expect(remote.uploads.isEmpty)
        #expect(try await entry("0001")?.state == BackupItemState.matched.rawValue)
        #expect(try await entry("0001")?.mountType == "")
    }

    /// Who puts the backup folder on an external storage wants the photos there: they must not be uploaded forever.
    @Test func aBackupFolderInAnotherStorageCountsButOnlyThatFolder() async throws {
        addPhotos(["0001", "0002"])
        let folder = BackupFolder.normalized(settings.folder)
        remote.state.withLock { state in
            state.folderMounts[folder] = "external"
            state.files = [
                onServer(resource("0001"), path: "\(folder)/2026/IMG_0001.heic", mountType: "external", id: 50),
                onServer(resource("0002", at: 3600), path: "/Elsewhere/IMG_0002.heic", mountType: "external", id: 51),
            ]
        }
        await engine.run(settings)
        #expect(remote.uploads == ["IMG_0002.heic"])
        #expect(try await entry("0001")?.mountType == "external")
    }

    /// Rows an earlier version matched there: they have no storage recorded.
    @Test func earlierMatchesInSomebodyElsesStorageAreTakenBack() async throws {
        addPhotos(["0001", "0002"])
        remote.state.withLock { state in
            state.files = [
                onServer(resource("0001"), path: "/Holiday/IMG_0001.heic", mountType: "", id: 50),
                onServer(resource("0002", at: 3600), path: "/Mine/IMG_0002.heic", mountType: "", id: 51),
            ]
        }
        await engine.run(settings)
        #expect(status.matched == 2)
        // As the earlier version left it: matched, and the first one is in a share really.
        try await engine.database.writer.write { db in try db.execute(sql: "UPDATE backupAsset SET mountType = NULL") }
        remote.state.withLock { $0.files[0].mountType = "shared" }

        // The server cannot say it: nothing changes, and it is asked again.
        remote.state.withLock { $0.mountError = .offline }
        await engine.run(settings)
        #expect(remote.uploads.isEmpty)
        #expect(try await entry("0001")?.mountType == nil)
        remote.state.withLock { $0.mountError = nil }

        await engine.run(settings)
        #expect(remote.uploads == ["IMG_0001.heic"])
        let first = try #require(try await entry("0001"))
        #expect(first.state == BackupItemState.uploaded.rawValue)
        #expect(first.serverFileId != 50)
        #expect(try await entry("0002")?.state == BackupItemState.matched.rawValue)
        // Asked once, not with every pass.
        let lookups = remote.state.withLock { $0.mountLookups }
        await engine.run(settings)
        #expect(remote.state.withLock { $0.mountLookups } == lookups)
    }

    // MARK: Counts

    @Test func theLedgerIsNotCountedAgainWithEveryFile() async throws {
        addPhotos(["0001", "0002"])
        await engine.run(settings)
        let few = await engine.ledgerCountReads
        #expect(status.uploaded == 2)
        addPhotos((100..<140).map { "0\($0)" })
        remote.state.withLock { $0.uploadErrors["IMG_0105.heic"] = .http(status: 500, message: nil) }
        await engine.run(settings)
        let many = await engine.ledgerCountReads
        // Each pass counts it the same number of times, however many files it uploads.
        #expect(many - few == few)
        let states = try await engine.database.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT state, count(*) AS n FROM backupAsset GROUP BY state").reduce(into: [String: Int]()) {
                $0[$1["state"]] = $1["n"]
            }
        }
        #expect(status.uploaded == states["uploaded"])
        #expect(status.failed == 1)
        #expect(status.pending == 0)
        #expect(status.pendingBytes == 0)
        // The bytes left went down file by file, and were never negative.
        let left = statuses.values.withLock { $0.map(\.pendingBytes) }
        #expect(left.contains(400) && left.contains(200) && left.allSatisfy { $0 >= 0 })
    }

    @Test func photosOfBurstsThatStayAreNotCalledBackedUp() async throws {
        addPhotos(["0001"])
        library.state.withLock { $0.burstFramesLeftOut = 9 }
        await engine.run(settings)
        #expect(status.phase == .upToDate)
        #expect(status.burstFramesLeftOut == 9)
    }

    @Test func theFailedOnesAreListedWithNameAndReason() async throws {
        addPhotos(["0001", "0002"])
        remote.state.withLock { $0.uploadErrors["IMG_0002.heic"] = .forbidden(message: nil) }
        await engine.run(settings)
        let failed = try await engine.failedEntries()
        #expect(failed.map(\.localIdentifier) == ["0002"])
        #expect(failed.first?.name == "IMG_0002.HEIC")
        #expect(failed.first?.lastError == NetworkError.forbidden(message: nil).localizedDescription)
    }

    /// "Try again" for one photo, also when its entry was written before the ledger kept the resource.
    @Test func aFailedPhotoIsTriedAgainAtOnceWhenTheUserAsks() async throws {
        addPhotos(["0001", "0002"])
        remote.state.withLock { $0.uploadError = .http(status: 500, message: nil) }
        await engine.run(settings)
        #expect(status.failed == 2)
        remote.state.withLock { $0.uploadError = nil }
        try await engine.database.writer.write { db in try db.execute(sql: "UPDATE backupAsset SET resource = NULL") }
        await engine.prioritize(["0002"])
        await engine.run(settings)
        #expect(remote.uploads == ["IMG_0002.heic"])
        #expect(status.failed == 1)
    }
}

@Suite struct BackupLedgerIndexTests {
    @Test func aServerFileIsFoundByIndex() throws {
        let database = try AccountDatabase.temporary()
        let plan = try database.writer.read { db in
            try Row.fetchAll(
                db, sql: "EXPLAIN QUERY PLAN SELECT state FROM backupAsset WHERE serverFileId = ? OR serverPath = ? LIMIT 1",
                arguments: [1, "/a"]
            ).map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.contains("backupAsset_serverFileId") }, "\(plan)")
        #expect(plan.contains { $0.contains("backupAsset_serverPath") }, "\(plan)")
        #expect(!plan.contains { $0.hasPrefix("SCAN") }, "\(plan)")
    }
}

// MARK: - Free up

extension FreeUpTests {
    private var options: FreeUpOptions { FreeUpOptions(keepRecent: .none, keepFavorites: false, keepHidden: false) }

    private func described(_ type: PHAssetResourceType, _ name: String, _ uti: String) -> BackupAssetInfo.Resource {
        BackupAssetInfo.Resource(type: type, name: name, uniformTypeIdentifier: uti, byteSize: 100)
    }

    @Test func anythingWithAPictureVideoOrSoundMustBeOnTheServer() {
        let photo = described(.photo, "a.heic", "public.heic")
        #expect(!DeviceCleanup.hasUnbackedResource([photo], required: [0]))
        #expect(DeviceCleanup.hasUnbackedResource([photo], required: []))
        // The recipe of an edit may go (the edited version itself may not).
        let recipe = described(.adjustmentData, "a.plist", "com.apple.property-list")
        #expect(!DeviceCleanup.hasUnbackedResource([photo, recipe], required: [0]))
        for other in [
            described(.fullSizePhoto, "FullSizeRender.heic", "public.heic"), described(.pairedVideo, "a.mov", "com.apple.quicktime-movie"),
            described(.fullSizePairedVideo, "b.mov", "com.apple.quicktime-movie"), described(.alternatePhoto, "a.jpg", "public.jpeg"),
            described(.adjustmentBasePhoto, "base.heic", "public.heic"), described(.audio, "a.m4a", "public.mpeg-4-audio"),
            // A kind a later system brings, and a type nobody knows.
            described(PHAssetResourceType(rawValue: 9_999) ?? .photoProxy, "x.heic", "public.heic"),
        ] {
            #expect(DeviceCleanup.hasUnbackedResource([photo, other], required: [0]), "\(other.name)")
            #expect(!DeviceCleanup.hasUnbackedResource([photo, other], required: [0, 1]), "\(other.name)")
        }
    }

    @Test func aBurstStaysWhileOneOfItsPhotosIsNotBackedUp() {
        var key = local("key")
        key.burstSiblings = ["picked", "left"]
        let entries = [entry("key", size: 100)]
        #expect(DeviceCleanup.keepReason(key, entries: entries, options: options, now: now) == .burst)
        #expect(DeviceCleanup.keepReason(key, entries: entries, options: options, now: now) { $0 == "picked" } == .burst)
        #expect(DeviceCleanup.keepReason(key, entries: entries, options: options, now: now) { _ in true } == nil)
    }

    @Test func aFileThatIsNotInTheUsersOwnStorageIsNeverOffered() async throws {
        // The ledger calls it backed up and the server lists it with the right size, but in a share.
        let asset = local("a")
        let listing = FakeListing(["/Photos": ["/Photos/a.photo": ServerFileInfo(fileId: 7, size: 100, isOwnStorage: false)]])
        let plan = try await DeviceCleanup.plan(
            [asset], ledger: ["a": [entry("a", fileId: 7, size: 100)]], options: options, listing: listing, now: now)
        #expect(plan.candidates.isEmpty)
        #expect(plan.kept[.otherStorage]?.count == 1)
        // The ledger knows it already: not even counted in the estimate.
        var known = entry("a", fileId: 7, size: 100)
        known.mountType = "external"
        #expect(DeviceCleanup.keepReason(asset, entries: [known], options: options, now: now) == .otherStorage)
    }
}

// MARK: - Memory cards

extension CardImportTests {
    /// A server that has a file with that name and size already.
    final class OccupiedRemote: CardImportRemote, Sendable {
        let answer: CardVerification
        init(_ answer: CardVerification) { self.answer = answer }

        func candidates(from start: Date, to end: Date) async throws -> [RemoteCandidate] { [] }

        func upload(file: URL, fileName: String, folder: String, capturedAt: Date?, progress: (@Sendable (Double) -> Void)?) async throws
            -> UploadedFile
        {
            UploadedFile(fileId: 1, path: folder + "/" + fileName, etag: nil, wasThere: true)
        }

        func verify(_ uploaded: UploadedFile, size: Int64, sha256: String?) async throws -> CardVerification { answer }
        func didUpload(_ uploaded: UploadedFile) async {}
    }

    @Test(arguments: [CardVerification.size, .checksum])
    func aFileThatWasThereLeavesTheCardOnlyWithItsChecksum(answer: CardVerification) async throws {
        let ledger = FileManager.default.temporaryDirectory.appending(path: "ledger-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: ledger) }
        let source = try FakeSource()
        let importer = CardImporter(
            remote: OccupiedRemote(answer), source: source,
            options: CardImportOptions(destination: DestinationPattern("/Photos/{yyyy}"), deleteAfterVerifiedUpload: true),
            ledgerURL: ledger)
        let result = await importer.run(CardGroup.groups([Self.item("IMG_0001.CR3")])) { _ in }
        #expect(result.phase == .finished)
        #expect(result.uploaded == 0)
        #expect(result.skipped == 1)
        #expect(source.deleted.withLock { $0 } == (answer == .checksum ? ["IMG_0001.CR3"] : []))
        #expect(result.keptOnCard == (answer == .checksum ? 0 : 1))
    }
}

// MARK: - Upload jobs

extension UploadJobsTests {
    @Test func aServerErrorForOneFileDoesNotStopTheJobsOfTheOthers() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        add(resource("0001"), resource("0002", at: 3600))
        remote.state.withLock { $0.uploadErrors["IMG_0001.heic"] = .http(status: 500, message: nil) }
        let engine = makeEngine()
        _ = await process(engine)
        #expect(service.open.map(\.resource.localIdentifier) == ["0002"])
        #expect(try await entry(engine, "0001")?.state == BackupItemState.failed.rawValue)
        #expect(try await entry(engine, "0001")?.attempts == 1)
    }
}

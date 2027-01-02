// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import PhotosModel
import PhotosNetworking
import PhotosStore

/// The device photo library as the backup engine sees it. `PhotoLibrarySource` is the real one; tests use a fake,
/// because PhotoKit cannot run in unit tests.
protocol BackupLibrary: Sendable {
    var isAuthorized: Bool { get }

    /// The user gave access to selected photos only.
    var isLimited: Bool { get }

    /// Resources of the assets selected by the settings, oldest first.
    ///
    /// `needsScan(localIdentifier, modificationDate)` is asked for every asset before its resources are read; reading them is
    /// the expensive part of a scan, so assets the ledger already knows completely are left out.
    ///
    /// - Parameter assets: only these assets (those that changed); nil: all of them.
    func scan(_ settings: BackupSettings, assets: Set<String>?, needsScan: (String, Date?) -> Bool) -> [BackupResource]

    /// A mark of the library's current state (a persistent change token), to ask later what changed since. Nil when the
    /// library cannot tell.
    var changeToken: Data? { get }

    /// The assets that were added, changed or deleted since `token`, as far as the settings select them. Nil when that
    /// cannot be told (the token is too old, or what changed concerns the selection itself): then everything is looked at.
    func changedAssets(since token: Data, settings: BackupSettings) -> Set<String>?

    /// How many photos of bursts the settings leave out: those that are neither the key photo nor picked by the user.
    func burstFramesLeftOut(_ settings: BackupSettings) -> Int

    /// Writes the resource into a file in a directory of its own (the engine deletes that directory afterwards).
    ///
    /// - Parameter allowNetwork: the data may be downloaded from iCloud. Without it a resource that is not on this device
    ///   throws `BackupDeviceError.needsICloudDownload`.
    func export(_ resource: BackupResource, settings: BackupSettings, allowNetwork: Bool) async throws -> URL
}

/// What keeps a resource from being read on this device.
public enum BackupDeviceError: Error, Sendable, Equatable, LocalizedError {
    /// Not enough free space on this device to write the file that would be uploaded.
    case outOfSpace
    /// The original is only in iCloud, and it may not be downloaded now.
    case needsICloudDownload

    public var errorDescription: String? {
        switch self {
        case .outOfSpace:
            #if os(macOS)
                String(localized: "There is not enough free space on this Mac to prepare the upload.", bundle: .module)
            #else
                String(localized: "There is not enough free space on this device to prepare the upload.", bundle: .module)
            #endif
        case .needsICloudDownload:
            String(localized: "The original is only in iCloud, and downloading from iCloud is turned off.", bundle: .module)
        }
    }
}

/// The server as the backup engine sees it.
protocol BackupRemote: Sendable {
    /// All media in the user's files whose capture time or modification time lies in the window.
    func candidates(from start: Date, to end: Date) async throws -> [RemoteCandidate]

    /// `nc:mount-type` of these files; those the server does not have are left out.
    func mountTypes(of fileIds: [FileID]) async throws -> [FileID: String]

    /// `nc:mount-type` of a folder; empty when it is in the user's own storage or does not exist yet.
    func mountType(ofFolder folder: String) async throws -> String

    /// Uploads a file; an existing file with the same name and size counts as uploaded (SPEC §7.18.4 layer 5).
    ///
    /// Requests are repeated after transient failures, and a large file that was interrupted continues where it stopped
    /// (`Uploader`).
    ///
    /// - Parameter conflict: `.skipIfSameSize`, or `.skipIfSameSizeOrTime` for a converted file (its bytes differ each time
    ///   it is converted).
    func upload(file: URL, fileName: String, folder: String, capturedAt: Date, conflict: Uploader.ConflictPolicy) async throws
        -> UploadedFile

    /// The first half of an upload that the system sends (`BackgroundUploads`): the same lookups as `upload`, and the PUT
    /// request instead of sending it.
    ///
    /// - Parameter reserved: destinations of uploads that are still on their way; they count as taken.
    func prepareUpload(
        file: URL, fileName: String, folder: String, capturedAt: Date, conflict: Uploader.ConflictPolicy, reserved: Set<String>
    ) async throws -> Uploader.Prepared

    /// The second half: what the server answered to the PUT. Throws what the answer's status stands for.
    func finishUpload(path: String, response: HTTPResponse) async throws -> UploadedFile

    /// A large file that the system uploads in chunks: the same lookups as `upload`, and the upload folder is created (or
    /// what an earlier attempt sent there is found). `chunkedServer` does the rest with `ChunkedUploadDriver`.
    func prepareChunkedUpload(
        file: URL, fileName: String, folder: String, capturedAt: Date, conflict: Uploader.ConflictPolicy, reserved: Set<String>
    ) async throws -> Uploader.PreparedChunked

    /// What the app asks the server about chunked uploads the system sends.
    var chunkedServer: any ChunkedUploadServer { get }

    /// An upload that PhotoKit sends from the photo library (SPEC §7.18.6 background-upload extension): the lookups for data
    /// of this size (layer 5), without a file here and without `OC-Checksum`.
    func prepareJobUpload(size: Int64, fileName: String, folder: String, capturedAt: Date, reserved: Set<String>) async throws
        -> Uploader.Prepared

    /// The file at `path` when it has this size.
    func existingFile(at path: String, size: Int64) async throws -> UploadedFile?

    /// Removes what interrupted uploads left on the server and nobody continued. Best effort.
    func removeStaleUploads() async

    func linkLivePhoto(imagePath: String, imageFileId: FileID, videoPath: String, videoFileId: FileID) async throws

    /// Puts the new file into the local index; fixes metadata the server could not read (SPEC §7.18.6).
    func didUpload(_ uploaded: UploadedFile, resource: BackupResource, metadataEditing: Bool) async
}

/// The real server.
struct PhotosBackupRemote: BackupRemote {
    let api: PhotosAPI
    let library: LibraryStore
    let database: AccountDatabase

    /// Remembers the upload folders of interrupted uploads in the account's database.
    var uploader: Uploader {
        var uploader = Uploader(dav: api.dav)
        uploader.folders = BackupUploadFolders(database: database)
        return uploader
    }

    /// The most server files asked for one backup round's time window.
    static let candidateLimit = 20_000

    func candidates(from start: Date, to end: Date) async throws -> [RemoteCandidate] {
        let mimes =
            MimeTypes.defaultImages + MimeTypes.extendedImages + MimeTypes.appleExtras + MimeTypes.defaultVideos + MimeTypes.extendedVideos
        let startSeconds = start.timeIntervalSince1970
        let endSeconds = end.timeIntervalSince1970
        // Also look 14 h around for EXIF times read without their offset.
        let search = DAVSearch(
            select: [
                DAVProp.fileId, DAVProp.contentType, DAVProp.size, DAVProp.lastModified, DAVProp.metadataOriginalDateTime,
                DAVProp.metadataSize, DAVProp.mountType,
            ],
            scopes: [DAVSearch.Scope(href: api.connection.filesHref("/"))],
            condition: .and([
                PhotosAPI.mimeCondition(mimes),
                .or([
                    .and([
                        .gte(DAVProp.metadataOriginalDateTime, String(Int64(startSeconds - 14 * 3600))),
                        .lte(DAVProp.metadataOriginalDateTime, String(Int64(endSeconds + 14 * 3600))),
                    ]),
                    .and([
                        .gte(DAVProp.lastModified, PhotosAPI.isoDate(startSeconds)),
                        .lte(DAVProp.lastModified, PhotosAPI.isoDate(endSeconds)),
                    ]),
                ]),
            ]),
            // Without a limit Nextcloud answers 100 results: in a busy time window the files after the hundredth were
            // not seen as already there, and their photos were uploaded once more (SPEC §22.4.2).
            limit: Self.candidateLimit
        )
        return try await api.dav.search(search, timeout: 300).compactMap { resource in
            guard let item = MediaParser.mediaItem(from: resource, connection: api.connection) else { return nil }
            return RemoteCandidate(
                fileId: item.fileId, path: item.path, kind: item.kind, size: item.size, capturedAt: item.capturedAt,
                modifiedAt: item.modifiedAt,
                width: item.width, height: item.height, mountType: item.mountType)
        }
    }

    func mountTypes(of fileIds: [FileID]) async throws -> [FileID: String] {
        var result: [FileID: String] = [:]
        for start in stride(from: 0, to: fileIds.count, by: 50) {
            let chunk = fileIds[start..<min(start + 50, fileIds.count)]
            let search = DAVSearch(
                select: [DAVProp.fileId, DAVProp.mountType], scopes: [DAVSearch.Scope(href: api.connection.filesHref("/"))],
                condition: .or(chunk.map { .eq(DAVProp.fileId, String($0)) }))
            for resource in try await api.dav.search(search) {
                guard let id = resource.int64(DAVProp.fileId) else { continue }
                result[id] = resource.string(DAVProp.mountType) ?? ""
            }
        }
        return result
    }

    func mountType(ofFolder folder: String) async throws -> String {
        do {
            let found = try await api.dav.propfind(api.connection.filesURL(folder), depth: 0, properties: [DAVProp.mountType])
            return found.first?.string(DAVProp.mountType) ?? ""
        } catch NetworkError.notFound {
            // It is created by the first upload.
            return ""
        }
    }

    func upload(file: URL, fileName: String, folder: String, capturedAt: Date, conflict: Uploader.ConflictPolicy) async throws
        -> UploadedFile
    {
        try await uploader.upload(file: file, fileName: fileName, folder: folder, capturedAt: capturedAt, conflict: conflict)
    }

    func prepareUpload(
        file: URL, fileName: String, folder: String, capturedAt: Date, conflict: Uploader.ConflictPolicy, reserved: Set<String>
    ) async throws -> Uploader.Prepared {
        try await uploader.prepare(
            file: file, fileName: fileName, folder: folder, capturedAt: capturedAt, conflict: conflict, reserved: reserved)
    }

    func prepareChunkedUpload(
        file: URL, fileName: String, folder: String, capturedAt: Date, conflict: Uploader.ConflictPolicy, reserved: Set<String>
    ) async throws -> Uploader.PreparedChunked {
        try await uploader.prepareChunked(
            file: file, fileName: fileName, folder: folder, capturedAt: capturedAt, conflict: conflict, reserved: reserved)
    }

    var chunkedServer: any ChunkedUploadServer { uploader }

    func prepareJobUpload(size: Int64, fileName: String, folder: String, capturedAt: Date, reserved: Set<String>) async throws
        -> Uploader.Prepared
    {
        try await uploader.prepare(
            size: size, fileName: fileName, folder: folder, capturedAt: capturedAt, conflict: .skipIfSameSize, reserved: reserved)
    }

    func existingFile(at path: String, size: Int64) async throws -> UploadedFile? {
        try await uploader.existingFile(at: path, size: size)
    }

    func finishUpload(path: String, response: HTTPResponse) async throws -> UploadedFile {
        try await uploader.finish(path: path, response: response)
    }

    func removeStaleUploads() async {
        await uploader.removeStaleUploads()
    }

    func linkLivePhoto(imagePath: String, imageFileId: FileID, videoPath: String, videoFileId: FileID) async throws {
        try await api.linkLivePhoto(imagePath: imagePath, imageFileId: imageFileId, videoPath: videoPath, videoFileId: videoFileId)
    }

    func didUpload(_ uploaded: UploadedFile, resource: BackupResource, metadataEditing: Bool) async {
        guard let item = try? await api.items(fileIds: [uploaded.fileId], properties: DAVProp.mediaIndex).first else { return }
        _ = try? library.upsert([item])
        guard metadataEditing, resource.mediaKind == .image, !item.hasLocation, let latitude = resource.latitude,
            let longitude = resource.longitude
        else { return }
        try? await api.setMetadata(userPath: item.path, latitude: latitude, longitude: longitude)
    }
}

/// The upload folders of interrupted chunked uploads, kept in the account's database (`syncState`), so they go with the account.
struct BackupUploadFolders: UploadFolderRegistry {
    static let key = "backup.uploadFolders"
    let database: AccountDatabase

    func entries() -> [String: Date] {
        ((try? database.writer.read { db in try Self.load(db) }) ?? [:]).mapValues { Date(timeIntervalSince1970: $0) }
    }

    func touch(_ name: String, at date: Date) {
        change { $0[name] = date.timeIntervalSince1970 }
    }

    func remove(_ name: String) {
        change { $0[name] = nil }
    }

    private func change(_ change: (inout [String: Double]) -> Void) {
        try? database.writer.write { db in
            var folders = try Self.load(db)
            change(&folders)
            let json = String(decoding: try JSONEncoder().encode(folders), as: UTF8.self)
            try db.execute(sql: "INSERT OR REPLACE INTO syncState(key, value) VALUES (?, ?)", arguments: [Self.key, json])
        }
    }

    private static func load(_ db: Database) throws -> [String: Double] {
        guard let json = try String.fetchOne(db, sql: "SELECT value FROM syncState WHERE key = ?", arguments: [key]) else { return [:] }
        return (try? JSONDecoder().decode([String: Double].self, from: Data(json.utf8))) ?? [:]
    }
}

// MARK: - Conditions

/// The part of the network path the backup rules look at.
struct BackupNetwork: Sendable, Equatable {
    var isConnected = true
    /// Cellular or a personal hotspot.
    var isExpensive = false
    /// Low Data Mode.
    var isConstrained = false
}

/// Why uploads wait.
enum BackupPause: Sendable, Equatable {
    case offline, wifi, lowData, lowPower, user
    /// Originals that are only in iCloud wait for Wi-Fi (SPEC §7.18.2); everything else went through.
    case iCloud

    var message: String {
        switch self {
        case .offline: String(localized: "Waiting for a network connection", bundle: .module)
        case .wifi: String(localized: "Waiting for Wi-Fi", bundle: .module)
        case .lowData: String(localized: "Paused in Low Data Mode", bundle: .module)
        case .lowPower: String(localized: "Paused in Low Power Mode", bundle: .module)
        case .user: String(localized: "Paused", bundle: .module)
        case .iCloud: String(localized: "Waiting for Wi-Fi to download originals from iCloud", bundle: .module)
        }
    }
}

/// Pure decisions of the backup run, so they are unit-tested.
enum BackupPolicy {
    /// Whether a resource may be uploaded now. An unknown network (`nil`, before the first path update) does not hold uploads back.
    static func pauseReason(_ settings: BackupSettings, network: BackupNetwork?, lowPower: Bool, isVideo: Bool) -> BackupPause? {
        if let network {
            if !network.isConnected { return .offline }
            if (settings.wifiOnly || (isVideo && settings.wifiOnlyForVideos)) && network.isExpensive { return .wifi }
            if network.isConstrained && !settings.allowLowDataMode { return .lowData }
        }
        if settings.pauseInLowPowerMode && lowPower { return .lowPower }
        return nil
    }

    // MARK: Failures

    /// Errors that will hit every other file as well: the run stops instead of exporting and failing the whole library.
    static func blocker(for error: any Error) -> BackupStatus.Blocker? {
        if isOutOfDeviceSpace(error) { return .deviceStorageFull }
        guard let error = error as? NetworkError else { return nil }
        switch error {
        case .insufficientStorage: return .insufficientStorage
        case .unauthorized: return .unauthorized
        case .forbidden: return .forbidden
        case .untrustedCertificate, .clientCertificateRequired: return .serverTrust
        default: return nil
        }
    }

    /// This device has no room for the file that would be uploaded: found before the export, or reported while writing.
    static func isOutOfDeviceSpace(_ error: any Error) -> Bool {
        if let error = error as? BackupDeviceError { return error == .outOfSpace }
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.Code.fileWriteOutOfSpace.rawValue { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError, underlying !== error {
            return isOutOfDeviceSpace(underlying)
        }
        return false
    }

    /// Room that stays free on the device beyond the exported file (the conversion to JPEG, the database, the system).
    static let deviceSpaceReserve: Int64 = 50 * 1024 * 1024

    /// Whether a resource of this size can be exported. Unknown values do not hold anything back.
    static func hasRoom(free: Int64?, size: Int64?) -> Bool {
        guard let free else { return true }
        return free >= (size ?? 0) + deviceSpaceReserve
    }

    /// Whether an original that is only in iCloud may be downloaded now: with "Download originals from iCloud", and not
    /// over a cellular connection, a personal hotspot or in Low Data Mode (SPEC §7.18.2: Wi-Fi only). An unknown network
    /// (`nil`) does not hold it back.
    static func allowsICloudDownload(_ settings: BackupSettings, network: BackupNetwork?) -> Bool {
        guard settings.downloadFromICloud else { return false }
        guard let network else { return true }
        return !network.isExpensive && !network.isConstrained
    }

    static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let error = error as? NetworkError, error == .cancelled { return true }
        return (error as? URLError)?.code == .cancelled
    }

    static let retryBase: TimeInterval = 15 * 60
    static let retryCap: TimeInterval = 24 * 3600

    /// How long a failed resource waits before its next attempt: 15 min, 1 h, 4 h, 16 h, then once a day.
    static func retryDelay(attempts: Int) -> TimeInterval {
        guard attempts > 0 else { return 0 }
        return min(retryCap, retryBase * pow(4, Double(min(attempts, 8) - 1)))
    }

    static func isBackingOff(_ entry: BackupLedgerEntry, now: Date) -> Bool {
        entry.state == BackupItemState.failed.rawValue
            && now.timeIntervalSince1970 < entry.updatedAt + retryDelay(attempts: entry.attempts)
    }

    /// Whether an upload's failure ends the pass instead of only this file's attempt (`blocker` aside): what every other
    /// file would meet as well (no connection, no answer in time, the server is in maintenance or asks to slow down).
    ///
    /// A locked file (423) and an error of the server (5xx, `isServerError`) are transient too, but they may concern this
    /// file only (its name, its size, a storage it goes to): it is recorded as failed, waits for its next attempt, and
    /// the pass goes on with the others. A server that is broken for all of them ends the pass after
    /// `maxServerFailures` files. (The outbox keeps retrying such a file; that is `NetworkError.isTransient`.)
    static func endsPass(_ error: NetworkError) -> Bool {
        switch error {
        case .offline, .timedOut, .transport, .maintenance, .rateLimited: true
        default: false
        }
    }

    /// The server answered with an error of its own. 503 is `maintenance` and 507 `insufficientStorage`.
    static func isServerError(_ error: any Error) -> Bool {
        guard case .http(let status, _)? = error as? NetworkError else { return false }
        return status >= 500
    }

    /// This many different files failing one after the other with an error of the server: it is the server, not the files.
    static let maxServerFailures = 5

    /// A file that ended this many passes (`endsPass`) is recorded as failed, so it waits for its next attempt like others.
    static let maxPassStops = 3

    /// `resources` with those that made trouble before at the end, each part in its order: a file the server never
    /// answers must not hold back what is behind it.
    static func deferring(_ keys: Set<BackupEngine.LedgerKey>, in resources: [BackupResource]) -> (
        first: [BackupResource], last: [BackupResource]
    ) {
        guard !keys.isEmpty else { return (resources, []) }
        return (
            resources.filter { !keys.contains(BackupEngine.LedgerKey($0)) }, resources.filter { keys.contains(BackupEngine.LedgerKey($0)) }
        )
    }

    // MARK: Scan

    static func isComplete(_ entry: BackupLedgerEntry) -> Bool {
        entry.state == BackupItemState.uploaded.rawValue || entry.state == BackupItemState.matched.rawValue
    }

    /// Left out on purpose (only in iCloud, and "Download originals from iCloud" is off).
    static func isSkipped(_ entry: BackupLedgerEntry) -> Bool {
        entry.state == BackupItemState.skipped.rawValue
    }

    /// PhotoKit modification dates against what the ledger stored (seconds; both may be missing).
    static func isModified(_ modifiedAt: Date?, since stored: Double?) -> Bool {
        switch (modifiedAt?.timeIntervalSince1970, stored) {
        case (nil, nil): false
        case (let current?, let stored?): abs(current - stored) > 1
        default: true
        }
    }

    /// Whether an asset's resources have to be read: not when the asset has not changed since and the ledger has what
    /// it needs about each of them: done, failed and still backing off, skipped, or waiting with the resource kept
    /// (`needsRead`).
    static func needsScan(entries: [BackupLedgerEntry], modifiedAt: Date?, now: Date) -> Bool {
        if entries.isEmpty { return true }
        return entries.contains { entry in
            if isModified(modifiedAt, since: entry.assetModifiedAt) { return true }
            return needsRead(entry, now: now)
        }
    }

    /// An entry that will be uploaded and does not have its resource (written by an earlier version, or "Upload anyway"
    /// on something that was matched): its asset has to be read.
    static func needsRead(_ entry: BackupLedgerEntry, now: Date) -> Bool {
        !(isComplete(entry) || isBackingOff(entry, now: now) || isSkipped(entry) || entry.resource != nil)
    }

    /// How long the server's "not there" holds for a resource that waits. Before its upload the destination is looked
    /// at anyway (layer 5: same name and size counts as uploaded); this is for copies that got onto the server under
    /// another name meanwhile (the Files app).
    static let serverCheckValidity: TimeInterval = 7 * 24 * 3600

    /// Whether the server has to be asked about a waiting resource before it is uploaded: it never was, the answer is
    /// old, or the asset changed since.
    static func needsServerCheck(_ entry: BackupLedgerEntry, modifiedAt: Date?, now: Date) -> Bool {
        guard let checkedAt = entry.checkedAt, !isModified(modifiedAt, since: entry.assetModifiedAt) else { return true }
        return now.timeIntervalSince1970 - checkedAt >= serverCheckValidity
    }

    /// How often a pass looks at the whole library instead of what changed since the last one.
    static let fullScanInterval: TimeInterval = 24 * 3600

    /// The settings that decide which assets are backed up, and whether the app may see all of them; when they change,
    /// the whole library is looked at again (what changed since the last pass says nothing about newly selected assets).
    static func scopeSignature(_ settings: BackupSettings, isLimited: Bool) -> String {
        let since = settings.since.map { String($0.timeIntervalSince1970) } ?? "-"
        let albums = settings.albumIdentifiers.sorted().joined(separator: ",")
        return "v1|\(settings.photos)|\(settings.videos)|\(since)|\(settings.includeHidden)|\(isLimited)|\(albums)"
    }

    /// The order of uploads: oldest first; the resources of an asset in the order the library lists them.
    static func isOlder(_ a: BackupResource, _ b: BackupResource) -> Bool {
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        if a.localIdentifier != b.localIdentifier { return a.localIdentifier < b.localIdentifier }
        return kindOrder(a.kind) < kindOrder(b.kind)
    }

    private static func kindOrder(_ kind: BackupResourceKind) -> Int {
        BackupResourceKind.allCases.firstIndex(of: kind) ?? 0
    }

    /// What a run does with one resource.
    enum Action: Equatable {
        /// Nothing to do.
        case done
        /// Nothing to upload, but the asset changed: remember its new modification date, so the next scan can skip it.
        case touch
        /// Failed before, not due yet.
        case waiting
        /// Check the server, upload when it is not there.
        case reconcile
        /// Upload without asking the matcher (a new edit, or the user's "Upload anyway").
        case upload
    }

    /// - Parameter retrySkipped: also take up what was skipped because it is only in iCloud (the setting changed, or the
    ///   user asks).
    static func action(
        for resource: BackupResource, entry: BackupLedgerEntry?, now: Date, retryFailed: Bool = false, retrySkipped: Bool = false
    ) -> Action {
        guard let entry else { return .reconcile }
        let modified = isModified(resource.modifiedAt, since: entry.assetModifiedAt)
        // The server still has the previous edit under the same name and capture time, so the matcher must not be asked.
        let replacesEdit = resource.isEdit && entry.serverFileId != nil
        switch BackupItemState(rawValue: entry.state) {
        case .uploaded, .matched:
            if isMismatch(resource, entry: entry) { return .reconcile }
            if modified, resource.isEdit {
                // Favouriting also changes the modification date; the same size means it is still the same edit.
                let sameData = resource.sizeFingerprint != nil && resource.sizeFingerprint == entry.fingerprint
                if !sameData, (resource.modifiedAt?.timeIntervalSince1970 ?? 0) > (entry.assetModifiedAt ?? 0) + 1 { return .upload }
            }
            return modified ? .touch : .done
        case .failed:
            if !modified, !retryFailed, isBackingOff(entry, now: now) { return .waiting }
            return replacesEdit ? .upload : .reconcile
        case .pending where entry.matchedBy == MatchReason.user.rawValue:
            return .upload
        case .skipped where !retrySkipped && !retryFailed:
            // No attempt until the setting changes; a changed asset is still the same asset in iCloud.
            return modified ? .touch : .done
        default:
            return replacesEdit ? .upload : .reconcile
        }
    }

    /// Earlier versions matched an edit or a RAW with the original on the server (same second, same number) and never
    /// uploaded it. Such an entry is checked again; a match by the same byte size stays.
    static func isMismatch(_ resource: BackupResource, entry: BackupLedgerEntry) -> Bool {
        guard entry.state == BackupItemState.matched.rawValue, let path = entry.serverPath,
            entry.matchedBy == MatchReason.serverTimeName.rawValue || entry.matchedBy == MatchReason.serverTimeSize.rawValue
        else { return false }
        let name = (path as NSString).lastPathComponent
        if BackupMatcher.isRaw(resource.local) != BackupMatcher.isRawName(name) { return true }
        return resource.isEdit && !BackupMatcher.isEditedName(name)
    }

    /// The settings that decide which resources an asset has; when they change, every asset is scanned again.
    ///
    /// "Download originals from iCloud" is part of it although it selects nothing: switching it looks at the skipped
    /// resources again.
    static func scanSignature(_ settings: BackupSettings) -> String {
        "v1|\(settings.edits.rawValue)|\(settings.livePhotos)|\(settings.downloadFromICloud)"
    }

    /// The resource of each asset that the Files app's record of "uploaded" stands for (SPEC §7.18.4 layer 2): the photo or
    /// video itself, or its edited version when only that is backed up. Files says nothing about a RAW file, an edit next
    /// to the original or the motion part of a Live Photo; those are looked up on the server.
    static func filesAppPrimary(_ resources: [BackupResource]) -> Set<BackupEngine.LedgerKey> {
        var byAsset: [String: [BackupResourceKind]] = [:]
        for resource in resources { byAsset[resource.localIdentifier, default: []].append(resource.kind) }
        return filesAppPrimary(kinds: byAsset)
    }

    /// The same, from the kinds of resources each asset has.
    static func filesAppPrimary(kinds byAsset: [String: [BackupResourceKind]]) -> Set<BackupEngine.LedgerKey> {
        var result = Set<BackupEngine.LedgerKey>()
        for (localIdentifier, kinds) in byAsset {
            let primary = kinds.first { $0 == .photo || $0 == .video } ?? kinds.first { $0 == .edited || $0 == .editedVideo }
            if let primary { result.insert(BackupEngine.LedgerKey(localIdentifier: localIdentifier, kind: primary.rawValue)) }
        }
        return result
    }

    /// Files up to the size the system uploads on its own go first, larger ones (which the app has to send itself, in
    /// chunks, while it runs) last: one big video at the head of the queue would otherwise hold back everything behind it
    /// whenever the app only gets a short time. Without a limit the order stays.
    static func uploadOrder(_ work: [BackupResource], backgroundLimit: Int64?) -> (first: [BackupResource], last: [BackupResource]) {
        guard let backgroundLimit else { return (work, []) }
        var first: [BackupResource] = []
        var last: [BackupResource] = []
        for resource in work {
            if (resource.byteSize ?? 0) > backgroundLimit { last.append(resource) } else { first.append(resource) }
        }
        return (first, last)
    }

    /// SPEC §7.18.4 layer 5 for a resource: a file of the same name and size at the destination is this one; for one that
    /// may be converted ("Most compatible", `MostCompatible`), also a file of the same name and capture time.
    static func conflictPolicy(_ resource: BackupResource, settings: BackupSettings) -> Uploader.ConflictPolicy {
        MostCompatible.mayConvert(resource, settings: settings) ? .skipIfSameSizeOrTime(resource.createdAt) : .skipIfSameSize
    }

    /// Exports above this size are kept when an upload is interrupted, so the next attempt does not read (or download
    /// from iCloud) the whole file again.
    static let keptExportMinimumSize: Int64 = 32 * 1024 * 1024

    /// Kept exports nobody came back for are removed after this time.
    static let keptExportAge: TimeInterval = 3 * 24 * 3600

    /// What a pass that ran to its end leaves behind (SPEC §7.18.7): "up to date" only when nothing failed and nothing waits.
    static func finalPhase(failed: Int, pending: Int) -> BackupStatus.Phase {
        if failed > 0 { return .incomplete(failed: failed) }
        return pending > 0 ? .idle : .upToDate
    }
}

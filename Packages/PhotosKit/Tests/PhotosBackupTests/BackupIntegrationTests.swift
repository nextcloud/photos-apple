// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import PhotosBackup
@testable import PhotosModel
@testable import PhotosNetworking
@testable import PhotosStore

/// Checks the reconciliation SEARCH against a real server (PHOTOS_IT_SERVER/USER/PASSWORD).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PHOTOS_IT_SERVER"] != nil))
struct BackupIntegrationTests {
    @Test func reconciliationSearchFindsKnownFiles() async throws {
        let env = ProcessInfo.processInfo.environment
        let user = env["PHOTOS_IT_USER"] ?? "admin"
        let http = HTTPClient(trustStore: TrustStore(directory: nil))
        let connection = ServerConnection(
            serverURL: URL(string: env["PHOTOS_IT_SERVER"]!)!, userId: user, loginName: user, appPassword: env["PHOTOS_IT_PASSWORD"] ?? "",
            userAgent: "tests")
        let api = PhotosAPI(dav: DAVClient(http: http, connection: connection), ocs: OCSClient(http: http, connection: connection))
        // A known photo from the index.
        let page = try await api.indexPage(
            sourceFolders: ["/"], mimeTypes: MimeTypes.defaultImages, properties: DAVProp.mediaIndex, before: nil, limit: 200)
        let photo = try #require(page.items.first { $0.capturedAt != nil && $0.width != nil && BackupNaming.number(in: $0.name) != nil })
        let captured = try #require(photo.capturedAt)

        let database = try AccountDatabase.temporary()
        let remote = PhotosBackupRemote(api: api, library: LibraryStore(database: database), database: database)
        let candidates = try await remote.candidates(from: captured.addingTimeInterval(-2), to: captured.addingTimeInterval(2))
        #expect(candidates.contains { $0.fileId == photo.fileId })

        // The device copy of that photo would be matched (same second, same dimensions, only candidate) or by its number.
        let local = LocalResource(
            localIdentifier: "x", kind: .image, createdAt: captured, originalName: photo.name, pixelWidth: photo.width,
            pixelHeight: photo.height)
        let match = BackupMatcher.match(local, candidates: candidates, localSiblings: [local])
        #expect(match != nil)
    }

    /// Whose storage a file is in, as the backup and free up ask it (round 13). PHOTOS_IT_SHARE and PHOTOS_IT_OWN: a folder
    /// somebody shared with the user and one of the user's own, each with an `a.jpg`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHOTOS_IT_SHARE"] != nil))
    func theServerSaysWhoseStorageAFileIsIn() async throws {
        let env = ProcessInfo.processInfo.environment
        let share = try #require(env["PHOTOS_IT_SHARE"])
        let own = try #require(env["PHOTOS_IT_OWN"])
        let user = env["PHOTOS_IT_USER"] ?? "admin"
        let http = HTTPClient(trustStore: TrustStore(directory: nil))
        let connection = ServerConnection(
            serverURL: URL(string: env["PHOTOS_IT_SERVER"]!)!, userId: user, loginName: user, appPassword: env["PHOTOS_IT_PASSWORD"] ?? "",
            userAgent: "tests")
        let api = PhotosAPI(dav: DAVClient(http: http, connection: connection), ocs: OCSClient(http: http, connection: connection))
        let database = try AccountDatabase.temporary()
        let remote = PhotosBackupRemote(api: api, library: LibraryStore(database: database), database: database)

        // Free up's listing.
        let listing = DAVServerFileListing(api: api)
        let shared = try #require(try await listing.files(in: share)["\(share)/a.jpg"])
        let mine = try #require(try await listing.files(in: own)["\(own)/a.jpg"])
        #expect(!shared.isOwnStorage)
        #expect(mine.isOwnStorage)
        // The check of earlier matches.
        let sharedId = try #require(shared.fileId)
        let ownId = try #require(mine.fileId)
        #expect(try await remote.mountTypes(of: [sharedId, ownId]) == [sharedId: "shared", ownId: ""])
        #expect(try await remote.mountType(ofFolder: share) == "shared")
        #expect(try await remote.mountType(ofFolder: own) == "")
        #expect(try await remote.mountType(ofFolder: own + "/not there yet") == "")
        // The reconciliation.
        let candidates = try await remote.candidates(from: Date(timeIntervalSinceNow: -7 * 86_400), to: Date())
        #expect(candidates.first { $0.fileId == sharedId }?.isOwnStorage == false)
        #expect(candidates.first { $0.fileId == ownId }?.isOwnStorage == true)
    }
}

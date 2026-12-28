// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import PhotosDomain
@testable import PhotosModel
@testable import PhotosNetworking
@testable import PhotosStore

/// The folders of "My Photos" and the shared ones of "All Photos" in the index (SPEC §23): read once when chosen, kept up
/// to date by the sync, gone when nothing asks for them any more.
@Suite(.serialized, .timeLimit(.minutes(1))) struct LibraryScopeSyncTests {
    let server = FakeDAVServer()
    let database: AccountDatabase
    let library: LibraryStore
    let engine: SyncEngine

    init() throws {
        database = try AccountDatabase.temporary()
        library = LibraryStore(database: database)
        engine = SyncEngine(
            api: server.api, database: database, features: ServerFeatures(serverVersion: ServerVersion(major: 36)), reconcileInterval: 0)
        server.state.withLock { $0.folders.formUnion(["/Scans", "/Scans/Old", "/Anna", "/Anna 2", "/Photos/Me"]) }
        server.put(
            file(1, "/Photos/a.jpg", time: 1000), file(2, "/Photos/Me/b.jpg", time: 2000),
            file(10, "/Scans/x.jpg", time: 1500), file(11, "/Scans/Old/y.jpg", time: 2500),
            file(20, "/Anna/p.jpg", time: 1700), file(21, "/Anna 2/q.jpg", time: 1800))
    }

    func file(_ id: FileID, _ path: String, time: Double) -> FakeDAVServer.File {
        FakeDAVServer.File(id: id, path: path, etag: "e\(id)", modified: time, captured: time)
    }

    func partner(_ path: String) -> PartnerFolder { PartnerFolder(path: path, ownerId: "anna", ownerDisplayName: "Anna") }

    func ids(_ scope: LibraryScope = .all) throws -> [FileID] {
        try library.scoped(LibraryScopeFilter.load(database, scope: scope)).gridItems(.all).map(\.fileId).sorted()
    }

    @Test func aPersonalFolderOutsideTheTimelineIsReadAloneAndLeavesAgain() async throws {
        await engine.sync()
        #expect(try ids() == [1, 2])
        server.clearRequests()

        try await engine.setPersonalFolders(["/Scans"])
        #expect(try ids(.mine) == [10, 11])
        #expect(try ids(.all) == [1, 2, 10, 11])
        #expect(server.requests(.indexByCapture).isEmpty, "the library is not read again")
        #expect(server.requests(.indexByModified).allSatisfy { $0.body.contains("/files/alice/Scans") })

        // A new photo there arrives with the usual sync; a reconciliation keeps the folder.
        server.put(file(12, "/Scans/new.jpg", time: 4000))
        await engine.sync()
        #expect(try ids(.mine) == [10, 11, 12])
        await engine.sync(forceReconcile: true)
        #expect(try ids(.mine) == [10, 11, 12])

        try await engine.setPersonalFolders([])
        #expect(try ids(.mine) == [1, 2])
        #expect(try ids(.all) == [1, 2])
        await engine.sync(forceReconcile: true)
        #expect(try ids(.all) == [1, 2], "a reconciliation does not bring them back")
    }

    @Test func aPersonalFolderInsideTheTimelineFoldersCostsNothing() async throws {
        await engine.sync()
        server.clearRequests()
        try await engine.setPersonalFolders(["/Photos/Me"])
        #expect(server.requests.isEmpty)
        #expect(try ids(.mine) == [2])
        try await engine.setPersonalFolders([])
        #expect(server.requests.isEmpty)
        #expect(try ids(.all) == [1, 2], "still a timeline folder")
    }

    @Test func nestedFoldersAreReadOnceAndTheOuterOneCanGo() async throws {
        await engine.sync()
        try await engine.setPersonalFolders(["/Scans", "/Scans/Old"])
        #expect(try ids(.mine) == [10, 11])
        server.clearRequests()
        try await engine.setPersonalFolders(["/Scans/Old"])
        #expect(try ids(.mine) == [11])
        #expect(try ids(.all) == [1, 2, 11])
        try await engine.setPersonalFolders(["/Scans/Old", "/Scans"])
        #expect(try ids(.all) == [1, 2, 10, 11])
    }

    /// The same folder shared with the user and chosen as personal: it stays while one of the two wants it.
    @Test func aFolderWantedTwiceStaysUntilNothingWantsIt() async throws {
        await engine.sync()
        try await engine.setPartnerFolders([partner("/Anna")])
        #expect(try ids(.mine) == [1, 2])
        try await engine.setPersonalFolders(["/Anna"])
        #expect(try ids(.mine) == [20], "chosen by the user: theirs")
        try await engine.setPartnerFolders([])
        #expect(try ids(.all) == [1, 2, 20])
        try await engine.setPersonalFolders([])
        #expect(try ids(.all) == [1, 2])
    }

    /// "Include all folders shared with me": ended shares leave, the picked ones are kept for when it is turned off.
    @Test func receivedFoldersComeAndGoBesideThePickedOnes() async throws {
        await engine.sync()
        try await engine.setPartnerFolders([partner("/Anna")])
        try await engine.setReceivedFolders([partner("/Anna"), partner("/Anna 2")])
        #expect(try ids() == [1, 2, 20, 21])
        try await engine.setReceivedFolders([partner("/Anna")])
        #expect(try ids() == [1, 2, 20], "the name of the other folder begins the same")
        try await engine.setReceivedFolders([])
        #expect(try ids() == [1, 2, 20], "picked before")
        try await engine.setPartnerFolders([])
        #expect(try ids() == [1, 2])
    }

    @Test func aFolderDeletedOnTheServerIsReportedAndComesBack() async throws {
        await engine.sync()
        try await engine.setPersonalFolders(["/Scans"])
        #expect(try SyncEngine.missingFolders(database).isEmpty)
        server.deleteFolder("/Scans")
        await engine.sync()
        #expect(try SyncEngine.missingFolders(database) == ["/Scans"])
        #expect(try ids(.all) == [1, 2])
        #expect(try ids(.mine).isEmpty)

        server.state.withLock { _ = $0.folders.insert("/Scans") }
        server.put(file(13, "/Scans/again.jpg", time: 5000))
        await engine.sync()
        #expect(try SyncEngine.missingFolders(database).isEmpty)
        #expect(try ids(.mine) == [13])

        // Not chosen any more: nothing to say about it.
        server.deleteFolder("/Scans")
        await engine.sync()
        try await engine.setPersonalFolders([])
        #expect(try SyncEngine.missingFolders(database).isEmpty)
    }

    @Test func aFolderDeletedInsideTheTimelineIsReportedToo() async throws {
        await engine.sync()
        try await engine.setPersonalFolders(["/Photos/Me"])
        server.deleteFolder("/Photos/Me")
        await engine.sync(forceReconcile: true)
        #expect(try SyncEngine.missingFolders(database) == ["/Photos/Me"])
        #expect(try ids(.mine).isEmpty)
    }

    /// A storage that is away answers with an error, not "not found": its photos stay.
    @Test func aFolderThatCannotBeReachedKeepsItsPhotos() async throws {
        await engine.sync()
        try await engine.setPersonalFolders(["/Scans"])
        server.state.withLock { $0.unavailable = ["/Scans"] }
        FakeDAVServer.bumpRootForTests(server)
        await engine.sync()
        #expect(try ids(.mine) == [10, 11])
        #expect(try SyncEngine.missingFolders(database).isEmpty)
    }

    /// The choice while a sync runs: neither the old nor the new folders are lost.
    @Test func aChoiceDuringASyncIsNotUndoneByIt() async throws {
        async let first: Void = engine.sync()
        try await engine.setPersonalFolders(["/Scans"])
        await first
        await engine.sync()
        #expect(try ids(.mine) == [10, 11])
        #expect(try ids(.all) == [1, 2, 10, 11])
    }

    @Test func theTopFolderIsNotRead() async throws {
        await engine.sync()
        server.clearRequests()
        try await engine.setPersonalFolders(["/"])
        #expect(server.requests.isEmpty)
        #expect(try ids(.mine) == [1, 2])
    }
}

extension FakeDAVServer {
    /// Something changed on the server, so that the next sync looks.
    static func bumpRootForTests(_ server: FakeDAVServer) { server.state.withLock { bumpRoot(&$0) } }
}

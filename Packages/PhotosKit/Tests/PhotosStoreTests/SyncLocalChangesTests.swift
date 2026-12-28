// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Synchronization
import Testing

@testable import PhotosModel
@testable import PhotosNetworking
@testable import PhotosStore

/// Changes the user makes while a sync is waiting for an answer (SPEC §5.4.5): the answer is older than they are.
@Suite(.serialized, .timeLimit(.minutes(5))) struct SyncLocalChangesTests {
    let server = FakeDAVServer()
    let database: AccountDatabase
    let library: LibraryStore

    init() throws {
        database = try AccountDatabase.temporary()
        library = LibraryStore(database: database)
        server.put(file(1, "/Photos/2025/a.jpg"), file(2, "/Photos/2025/b.jpg"), file(3, "/Photos/2026/c.jpg"))
    }

    func file(_ id: FileID, _ path: String, etag: String? = nil) -> FakeDAVServer.File {
        FakeDAVServer.File(id: id, path: path, etag: etag ?? "e\(id)", modified: 1000 + Double(id), captured: 1000 + Double(id))
    }

    func engine() -> SyncEngine {
        SyncEngine(
            api: server.api, database: database, features: ServerFeatures(serverVersion: ServerVersion(major: 36)), reconcileInterval: 600)
    }

    enum Walk: CaseIterable { case full, targeted }

    /// Syncs once, changes photo 1 on the server, and syncs again; `change` runs while the server works on the request for
    /// the photos that differ. True when it ran.
    func syncWith(_ walk: Walk, change: @escaping @Sendable () async -> Void) async throws -> Bool {
        let engine = engine()
        await engine.sync(reconcile: .opened)
        server.put(file(1, "/Photos/2025/a.jpg", etag: "e1-new"), file(2, "/Photos/2025/b.jpg", etag: "e2-new"))
        let ran = Mutex(false)
        server.gate.withLock { gate in
            gate = { request in
                guard case .byIds(let ids) = request.kind, ids.contains(1) else { return }
                guard
                    ran.withLock({ ran in
                        defer { ran = true }; return !ran
                    })
                else { return }
                await change()
            }
        }
        switch walk {
        case .full: await engine.sync(forceReconcile: true)
        case .targeted: await engine.sync(reconcile: .opened)
        }
        server.gate.withLock { $0 = nil }
        // The photo nobody touched here shows that the answer was used.
        #expect(try library.item(2)?.etag == "e2-new")
        return ran.withLock { $0 }
    }

    /// Queued while the request is under way and not sent yet: the photo stays deleted, the other a favourite.
    @Test(arguments: Walk.allCases) func queuedChangesAreNotOverwritten(_ walk: Walk) async throws {
        let outbox = Outbox(api: server.api, database: database, retryDelay: { _ in 3600 })
        server.statusOverride.withLock { $0 = { ["DELETE", "PROPPATCH"].contains($0.method) ? 503 : nil } }
        let ran = try await syncWith(walk) {
            try? await outbox.enqueue([.delete(fileId: 1, path: "/Photos/2025/a.jpg")])
            await outbox.waitUntilIdle()
        }
        #expect(ran)
        #expect(try await outbox.pendingCount() == 1)
        #expect(try library.item(1) == nil)
    }

    /// Queued and carried out while the request is under way: the answer still shows the photo as it was.
    @Test(arguments: Walk.allCases) func finishedChangesAreNotOverwritten(_ walk: Walk) async throws {
        let outbox = Outbox(api: server.api, database: database, retryDelay: { _ in 3600 })
        let server = server
        let ran = try await syncWith(walk) {
            try? await outbox.enqueue([.favorite(fileId: 1, path: "/Photos/2025/a.jpg", value: true)])
            await outbox.waitUntilIdle()
            // What the server worked out before the change.
            server.setFavorite(1, false)
            server.afterResponse.withLock { after in
                after = { request, state in if case .byIds = request.kind { state.files[1]?.favorite = true } }
            }
        }
        #expect(ran)
        #expect(try await outbox.pendingCount() == 0)
        #expect(try library.item(1)?.isFavorite == true)
    }

    /// A favourite set while the server lists the favourites.
    @Test func favouritesListedBeforeAChangeDoNotUndoIt() async throws {
        let engine = engine()
        await engine.sync(reconcile: .opened)
        let outbox = Outbox(api: server.api, database: database, retryDelay: { _ in 3600 })
        let server = server
        server.gate.withLock { gate in
            gate = { request in
                guard request.kind == .favorites else { return }
                try? await outbox.enqueue([.favorite(fileId: 3, path: "/Photos/2026/c.jpg", value: true)])
                await outbox.waitUntilIdle()
                server.setFavorite(3, false)
            }
        }
        await engine.sync()
        #expect(try library.item(3)?.isFavorite == true)
        // The next sync asks after the change: the server's answer counts again.
        server.gate.withLock { $0 = nil }
        await engine.sync()
        #expect(try library.item(3)?.isFavorite == false)
    }

    /// Other folders in the timeline empty the index; what the user set up in other features is kept.
    @Test func emptyingTheIndexKeepsSettings() async throws {
        for key in AccountDatabase.settingKeys { try database.setSyncValue(key, "kept") }
        try database.setSyncValue("lastDeltaSync", "1")
        try library.upsert([MediaItem(fileId: 1, path: "/a.jpg", mimeType: "image/jpeg", etag: "e")])
        try library.deleteIndex()
        #expect(try library.count() == 0)
        #expect(try database.syncValue("lastDeltaSync") == nil)
        for key in AccountDatabase.settingKeys { #expect(try database.syncValue(key) == "kept", "\(key)") }
    }

    @Test func onlyTheLastFinishedOperationsAreKept() throws {
        try database.writer.write { db in
            try db.execute(sql: "INSERT INTO finishedOperation(sequence, fileId) VALUES (5, 1), (6, 2)")
            let mark = try FinishedOperations.mark(db)
            #expect(mark == 6)
            try db.execute(sql: "INSERT INTO finishedOperation(sequence, fileId) VALUES (?, 3)", arguments: [FinishedOperations.kept + 5])
            try FinishedOperations.note(4, db: db)
            #expect(try FinishedOperations.fileIds(since: 0, db: db) == [3, 4])
            #expect(try FinishedOperations.fileIds(since: FinishedOperations.kept + 5, db: db) == [4])
        }
    }
}

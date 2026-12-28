// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Testing

@testable import PhotosModel
@testable import PhotosNetworking
@testable import PhotosStore

/// The queue while the server does not let the account in, and on a device without room (SPEC §5.4.5).
@Suite(.timeLimit(.minutes(5))) struct OutboxAccessTests {
    let server = FakeDAVServer()
    let database: AccountDatabase
    let library: LibraryStore

    init() throws {
        database = try AccountDatabase.temporary()
        library = LibraryStore(database: database)
        for (id, path) in [(FileID(1), "/Photos/a.jpg"), (2, "/Photos/b.jpg"), (3, "/Photos/c.jpg")] {
            server.put(FakeDAVServer.File(id: id, path: path, etag: "e\(id)", modified: 1000, captured: 1000))
            try library.upsert([MediaItem(fileId: id, path: path, mimeType: "image/jpeg", etag: "e\(id)")])
        }
    }

    func outbox(retryDelay: TimeInterval = 3600) -> Outbox {
        Outbox(api: server.api, database: database, retryDelay: { _ in retryDelay })
    }

    func rowCount() throws -> Int {
        try database.writer.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM operation") ?? 0 }
    }

    /// A login that expired is no answer to the edits: none of them may fail for good, and none may lose what the user sees.
    @Test func anExpiredLoginPausesTheQueue() async throws {
        let outbox = outbox()
        server.statusOverride.withLock { $0 = { _ in 401 } }
        try await outbox.enqueue([
            .favorite(fileId: 1, path: "/Photos/a.jpg", value: true), .delete(fileId: 2, path: "/Photos/b.jpg"),
        ])
        await outbox.waitUntilIdle()
        #expect(await outbox.isWaitingForAccess)
        #expect(try await outbox.failedOperations().isEmpty)
        #expect(try await outbox.pendingCount() == 2)
        #expect(try library.item(1)?.isFavorite == true)
        #expect(try library.item(2) == nil)

        // While it waits, new changes are kept too, and nothing is sent.
        server.clearRequests()
        try await outbox.enqueue([.favorite(fileId: 3, path: "/Photos/c.jpg", value: true)])
        await outbox.waitUntilIdle()
        #expect(server.requests.isEmpty)
        #expect(try await outbox.pendingCount() == 3)

        // Logged in again: everything runs, without waiting for the retry an hour from now.
        server.statusOverride.withLock { $0 = nil }
        await outbox.accessRestored()
        await outbox.waitUntilIdle()
        #expect(try await outbox.pendingCount() == 0)
        #expect(await outbox.isWaitingForAccess == false)
        #expect(server.file(1)?.favorite == true)
        #expect(server.file(2) == nil)
        #expect(server.file(3)?.favorite == true)
    }

    /// One stray 401 of a server that is fine does not need anybody to call.
    @Test func theQueueLooksAgainByItself() async throws {
        let outbox = outbox(retryDelay: 0.2)
        server.statusOverride.withLock { $0 = { _ in 401 } }
        try await outbox.enqueue([.favorite(fileId: 1, path: "/Photos/a.jpg", value: true)])
        await outbox.waitUntilIdle()
        server.statusOverride.withLock { $0 = nil }
        await outbox.waitUntilIdle(retriesDueWithin: 60)
        #expect(try await outbox.pendingCount() == 0)
        #expect(server.file(1)?.favorite == true)
    }

    /// `accessRestored` comes after every sync: it must not make the operations that wait for a retry run early.
    @Test func accessRestoredLeavesOtherRetriesAlone() async throws {
        let outbox = outbox()
        server.statusOverride.withLock { $0 = { _ in 503 } }
        try await outbox.enqueue([.favorite(fileId: 1, path: "/Photos/a.jpg", value: true)])
        await outbox.waitUntilIdle()
        server.statusOverride.withLock { $0 = nil }
        server.clearRequests()
        await outbox.accessRestored()
        await outbox.waitUntilIdle()
        #expect(server.requests.isEmpty)
        #expect(try await outbox.pendingCount() == 1)
    }

    @Test func certificateErrorsAreAccessProblems() {
        #expect(Outbox.isAccessProblem(.unauthorized))
        #expect(Outbox.isAccessProblem(.untrustedCertificate(host: "h", certificate: nil)))
        #expect(Outbox.isAccessProblem(.clientCertificateRequired(host: "h")))
        #expect(!Outbox.isAccessProblem(.notFound))
        #expect(!Outbox.isAccessProblem(.forbidden(message: nil)))
        #expect(!Outbox.isAccessProblem(.offline))
    }

    /// The server did it, but its row could not be removed (no room on the device): it is not sent again, and what comes
    /// after it waits until it can be recorded.
    @Test func aFinishedOperationIsNotSentAgain() async throws {
        let outbox = outbox()
        try await database.writer.write { db in
            try db.execute(sql: "CREATE TRIGGER full BEFORE DELETE ON operation BEGIN SELECT RAISE(ABORT, 'no room'); END")
        }
        try await outbox.enqueue([.favorite(fileId: 1, path: "/Photos/a.jpg", value: true)])
        await outbox.waitUntilIdle()
        #expect(server.requests(.proppatch).count == 1)
        #expect(try rowCount() == 1)

        await outbox.kickNow()
        await outbox.waitUntilIdle()
        #expect(server.requests(.proppatch).count == 1)

        // Room again: the row goes, still without a second request.
        try await database.writer.write { db in try db.execute(sql: "DROP TRIGGER full") }
        try await outbox.enqueue([.favorite(fileId: 2, path: "/Photos/b.jpg", value: true)])
        await outbox.kickNow()
        await outbox.waitUntilIdle()
        #expect(server.requests(.proppatch).map(\.path) == ["/Photos/a.jpg", "/Photos/b.jpg"])
        #expect(try rowCount() == 0)
    }

    /// What could not be noted before is not sent: its outcome could not be recorded either.
    @Test func nothingIsSentWithoutRoomToRecordIt() async throws {
        let outbox = outbox()
        try await database.writer.write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER full BEFORE INSERT ON syncState WHEN NEW.key = '\(Outbox.inFlightKey)'
                    BEGIN SELECT RAISE(ABORT, 'no room'); END
                    """)
        }
        try await outbox.enqueue([.delete(fileId: 1, path: "/Photos/a.jpg")])
        await outbox.waitUntilIdle()
        #expect(server.requests.isEmpty)
        #expect(try await outbox.pendingCount() == 1)
        try await database.writer.write { db in try db.execute(sql: "DROP TRIGGER full") }
        await outbox.kickNow()
        await outbox.waitUntilIdle()
        #expect(server.file(1) == nil)
        #expect(try rowCount() == 0)
    }
}

// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import GRDB
import PhotosModel

/// The files whose queued changes the server carried out last, in order (SPEC §5.4.5).
///
/// A sync asks the server, and the answer arrives seconds later. A change the user made here that ran in between is no
/// longer in the outbox, but the answer may still show the file as it was before: written into the index, it would bring
/// a deleted photo back or flip a favourite. The sync takes a `mark` before it asks and leaves the files alone that were
/// noted since. A counter, not a time: the clock may be set meanwhile.
enum FinishedOperations {
    /// How many are kept. More than this many changes carried out during one request would be needed to miss one.
    static let kept: Int64 = 20_000

    static func migrate(_ db: Database) throws {
        try db.create(table: "finishedOperation") { t in
            t.autoIncrementedPrimaryKey("sequence")
            t.column("fileId", .integer).notNull()
        }
    }

    static func note(_ fileId: FileID, db: Database) throws {
        try db.execute(sql: "INSERT INTO finishedOperation(fileId) VALUES (?)", arguments: [fileId])
        try db.execute(sql: "DELETE FROM finishedOperation WHERE sequence <= ?", arguments: [db.lastInsertedRowID - kept])
    }

    /// The last change so far.
    static func mark(_ db: Database) throws -> Int64 {
        try Int64.fetchOne(db, sql: "SELECT max(sequence) FROM finishedOperation") ?? 0
    }

    static func fileIds(since mark: Int64, db: Database) throws -> Set<FileID> {
        Set(try FileID.fetchAll(db, sql: "SELECT fileId FROM finishedOperation WHERE sequence > ?", arguments: [mark]))
    }
}

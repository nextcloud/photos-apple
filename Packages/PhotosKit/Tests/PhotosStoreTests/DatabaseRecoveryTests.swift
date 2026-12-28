// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Testing

@testable import PhotosModel
@testable import PhotosStore

/// A database that cannot be opened (SPEC §5.4.2): what is wrong with it, and what is kept when it is replaced.
@Suite(.timeLimit(.minutes(5))) struct DatabaseRecoveryTests {
    let directory: URL
    var url: URL { directory.appending(path: "library.sqlite") }

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "recovery-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// A database as the app leaves it: photos, two waiting changes, a ledger, pins, people and settings.
    func makeDatabase(ledger: Int = 50) throws {
        let database = try AccountDatabase(url: url)
        let operations: [PendingOperation] = [
            .favorite(fileId: 1, path: "/a.jpg", value: true), .delete(fileId: 2, path: "/b.jpg"),
        ]
        try database.writer.write { db in
            for id in FileID(1)...20 {
                try MediaItem(fileId: id, path: "/\(id).jpg", mimeType: "image/jpeg", etag: "e").insert(db)
            }
            for operation in operations {
                try db.execute(
                    sql: "INSERT INTO operation(kind, payload, state, createdAt, fileId) VALUES (?, ?, 'pending', 0, ?)",
                    arguments: [operation.kind, String(decoding: try JSONEncoder().encode(operation), as: UTF8.self), operation.fileId])
            }
            for n in 0..<ledger {
                try db.execute(
                    sql: """
                        INSERT INTO backupAsset(localIdentifier, resourceKind, state, serverPath, updatedAt)
                        VALUES (?, 'photo', 'done', ?, 0)
                        """,
                    arguments: ["asset-\(n)", "/Photos/\(String(repeating: "x", count: 200))/\(n).jpg"])
            }
            try db.execute(sql: "INSERT INTO offlinePin(id, title, createdAt) VALUES ('file:1', 'One', 0)")
            try db.execute(sql: "INSERT INTO offlineFile(fileId, etag, localPath, bytes, downloadedAt) VALUES (1, 'e', 'p', 1, 0)")
            try db.execute(
                sql: """
                    INSERT INTO smartOfflineFile(fileId, etag, quality, localPath, bytes, keptAt, reason)
                    VALUES (1, 'e', 'q', 'p', 1, 0, 'r')
                    """)
            try db.execute(sql: "INSERT INTO smartAlbum(id, name, filters, isLocal) VALUES ('s', 'Smart', '{}', 1)")
            try db.execute(sql: "INSERT INTO familyDecision(fileId, decision, decidedAt) VALUES (1, 'moved', 0)")
            try db.execute(sql: "INSERT INTO deviceMirror(fileId, etag, localIdentifier) VALUES (1, 'e', 'l')")
            try db.execute(sql: "INSERT INTO devicePerson(id, name) VALUES (7, 'Ada')")
            try db.execute(sql: "INSERT INTO deviceFace(id, fileId, etag, x, y, width, height, personId) VALUES (1, 1, 'e', 0, 0, 1, 1, 7)")
            try db.execute(sql: "INSERT INTO deviceFaceRejection(faceId, personId) VALUES (1, 7)")
            try db.execute(sql: "INSERT INTO deviceFaceScan(fileId, etag, faceCount, scannedAt) VALUES (1, 'e', 1, 0)")
        }
        try database.setSyncValue("lastDeltaSync", "123")
        try database.setSyncValue("backup.uploadFolders", "[\"/Photos\"]")
        try database.writer.close()
    }

    func count(_ table: String, _ database: AccountDatabase) throws -> Int {
        try database.writer.read { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM \(table)") ?? 0 }
    }

    /// Overwrites the pages in the middle of the file, as a dying disk does; the first ones (schema) stay.
    func damage(from: Double, to: Double) throws {
        let size = try #require(try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int)
        let handle = try FileHandle(forWritingTo: url)
        let page = 4096
        let start = Int(Double(size / page) * from) * page
        let end = Int(Double(size / page) * to) * page
        try handle.seek(toOffset: UInt64(start))
        try handle.write(contentsOf: Data(repeating: 0xA5, count: end - start))
        try handle.close()
    }

    // MARK: Which problem

    @Test func problemsAreToldApart() {
        #expect(DatabaseProblem(DatabaseError(resultCode: .SQLITE_FULL)) == .diskFull)
        #expect(DatabaseProblem(DatabaseError(resultCode: .SQLITE_CORRUPT)) == .damaged)
        #expect(DatabaseProblem(DatabaseError(resultCode: .SQLITE_NOTADB)) == .damaged)
        #expect(DatabaseProblem(DatabaseError(resultCode: .SQLITE_BUSY)) == .unavailable)
        // An I/O error on a full volume is the full volume, not a damaged file.
        #expect(DatabaseProblem(DatabaseError(resultCode: .SQLITE_IOERR), freeBytes: 1000) == .diskFull)
        #expect(DatabaseProblem(DatabaseError(resultCode: .SQLITE_IOERR), freeBytes: 1 << 40) == .unavailable)
        #expect(DatabaseProblem(DatabaseError(resultCode: .SQLITE_CANTOPEN)) == .unavailable)
        #expect(DatabaseProblem(CocoaError(.fileWriteOutOfSpace)) == .diskFull)
        #expect(DatabaseProblem(DatabaseError(resultCode: .SQLITE_ERROR, message: "no such table")) == .other("no such table"))
    }

    @Test func aFileThatIsNoDatabaseIsDamaged() throws {
        try Data(repeating: 0x41, count: 10_000).write(to: url)
        #expect(throws: (any Error).self) {
            do { _ = try AccountDatabase(url: url) } catch {
                #expect(DatabaseProblem(error) == .damaged)
                throw error
            }
        }
        let outcome = try DatabaseRecovery.rebuild(url)
        #expect(outcome.changes == 0)
        #expect(!outcome.isComplete)
        // Set aside, never deleted.
        let aside = try #require(outcome.setAside)
        #expect(try Data(contentsOf: aside) == Data(repeating: 0x41, count: 10_000))
        #expect(try count("media", AccountDatabase(url: url)) == 0)
    }

    // MARK: What is kept

    @Test func whatOnlyTheDeviceKnowsIsKept() throws {
        try makeDatabase()
        let outcome = try DatabaseRecovery.rebuild(url)
        #expect(outcome.changes == 2)
        #expect(outcome.backupEntries == 50)
        #expect(outcome.isComplete)
        let database = try AccountDatabase(url: url)
        for table in DatabaseRecovery.tables { #expect(try count(table, database) > 0, "\(table)") }
        // The index is read from the server again: also what the sync knew is gone.
        #expect(try count("media", database) == 0)
        #expect(try database.syncValue("lastDeltaSync") == nil)
        #expect(try database.syncValue("backup.uploadFolders") == "[\"/Photos\"]")
        let pending = try database.writer.read { db in try Outbox.pendingFileIds(db) }
        #expect(pending == [1, 2])
        #expect(try database.writer.read { db in try String.fetchOne(db, sql: "SELECT name FROM devicePerson WHERE id = 7") } == "Ada")
        let aside = try #require(outcome.setAside)
        #expect(FileManager.default.fileExists(atPath: aside.path(percentEncoded: false)))
    }

    /// The rows in front of and behind the damaged pages are kept, and the outcome says that some may be missing.
    @Test func partOfADamagedTableIsKept() throws {
        try makeDatabase(ledger: 5000)
        try damage(from: 0.55, to: 0.6)
        let outcome = try DatabaseRecovery.rebuild(url)
        #expect(!outcome.isComplete)
        #expect(outcome.changes == 2)
        #expect(outcome.backupEntries > 2000)
        #expect(outcome.backupEntries < 5000)
        let database = try AccountDatabase(url: url)
        #expect(try count("backupAsset", database) == outcome.backupEntries)
    }

    /// A database from before the outbox knew its files, damaged before the update migrated it.
    @Test func aDatabaseOfAnOldVersionIsSalvaged() throws {
        let old = try DatabaseQueue(path: url.path(percentEncoded: false))
        try AccountDatabase.migrator.migrate(old, upTo: "v1")
        let operation = PendingOperation.favorite(fileId: 9, path: "/a.jpg", value: true)
        try old.write { db in
            try db.execute(
                sql: "INSERT INTO operation(kind, payload, createdAt) VALUES ('favorite', ?, 0)",
                arguments: [String(decoding: try JSONEncoder().encode(operation), as: UTF8.self)])
        }
        try old.close()
        let outcome = try DatabaseRecovery.rebuild(url)
        #expect(outcome.changes == 1)
        let database = try AccountDatabase(url: url)
        #expect(try database.writer.read { db in try Outbox.pendingFileIds(db) } == [9])
    }

    @Test func twoRebuildsKeepBothFiles() throws {
        try makeDatabase()
        let now = Date()
        let first = try DatabaseRecovery.rebuild(url, now: now) { try AccountDatabase(url: $0) }
        let second = try DatabaseRecovery.rebuild(url, now: now) { try AccountDatabase(url: $0) }
        #expect(first.setAside != second.setAside)
        #expect(second.changes == 2)
    }

    // MARK: Damage found while running

    @Test func onlyASuspectDatabaseIsChecked() throws {
        try makeDatabase(ledger: 5000)
        let marker = DatabaseRecovery.suspectMarker(url)
        // Damaged, but nothing noticed it: opening stays free of a check of the whole file.
        try damage(from: 0.5, to: 0.6)
        try DatabaseRecovery.checkIfSuspect(url)
        DatabaseRecovery.noteFailure(DatabaseError(resultCode: .SQLITE_BUSY), of: url)
        #expect(!FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))
        DatabaseRecovery.noteFailure(DatabaseError(resultCode: .SQLITE_CORRUPT), of: url)
        #expect(FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))
        #expect(throws: DatabaseError.self) { try DatabaseRecovery.checkIfSuspect(url) }
        _ = try DatabaseRecovery.rebuild(url)
        #expect(!FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))
        try DatabaseRecovery.checkIfSuspect(url)
    }

    @Test func aFalseAlarmIsForgotten() throws {
        try makeDatabase()
        DatabaseRecovery.noteFailure(DatabaseError(resultCode: .SQLITE_CORRUPT), of: url)
        try DatabaseRecovery.checkIfSuspect(url)
        #expect(!FileManager.default.fileExists(atPath: DatabaseRecovery.suspectMarker(url).path(percentEncoded: false)))
    }

    /// No room for the new database: the old file is back at its place, with everything in it.
    @Test func aFailedRebuildPutsTheFileBack() throws {
        try makeDatabase()
        #expect(throws: DatabaseError.self) {
            try DatabaseRecovery.rebuild(url, now: Date()) { url in
                try Data("half made".utf8).write(to: url)
                throw DatabaseError(resultCode: .SQLITE_FULL)
            }
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        #expect(files.contains("library.sqlite") && !files.contains { $0.hasPrefix("library-damaged") }, "\(files)")
        #expect(try count("operation", AccountDatabase(url: url)) == 2)
    }
}

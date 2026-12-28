// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import OSLog
import PhotosModel

/// Why an account's database cannot be used (SPEC §5.4.2). None of these means that the user is signed out.
public enum DatabaseProblem: Sendable, Equatable {
    /// The device has no room for the database to work.
    case diskFull
    /// The file cannot be reached right now (another process holds it, the device was not unlocked since it started).
    case unavailable
    /// The file is damaged.
    case damaged
    /// Anything else, with what the database said (a migration that failed).
    case other(String)

    /// - Parameter freeBytes: the room left on the volume; a full disk also shows up as a plain I/O error.
    public init(_ error: any Error, freeBytes: Int64? = nil) {
        if let error = error as? DatabaseError {
            switch error.resultCode {
            case .SQLITE_FULL: self = .diskFull
            case .SQLITE_CORRUPT, .SQLITE_NOTADB: self = .damaged
            case .SQLITE_IOERR, .SQLITE_CANTOPEN:
                self = freeBytes.map { $0 < Self.minimumFreeBytes } == true ? .diskFull : .unavailable
            case .SQLITE_BUSY, .SQLITE_LOCKED, .SQLITE_PERM, .SQLITE_AUTH, .SQLITE_READONLY, .SQLITE_INTERRUPT, .SQLITE_ABORT:
                self = .unavailable
            default: self = .other(error.message ?? error.localizedDescription)
            }
        } else if (error as? CocoaError)?.code == .fileWriteOutOfSpace || (error as? POSIXError)?.code == .ENOSPC {
            self = .diskFull
        } else if (error as NSError).domain == NSCocoaErrorDomain {
            self = freeBytes.map { $0 < Self.minimumFreeBytes } == true ? .diskFull : .unavailable
        } else {
            self = .other(error.localizedDescription)
        }
    }

    /// Below this SQLite cannot be expected to write its log.
    static let minimumFreeBytes: Int64 = 10_000_000
}

/// Sets a damaged database aside and starts a new one with what only the old one knew (SPEC §5.4.2).
///
/// The index (photos, albums, search) is a copy of what the server has and is read again. What is not on the server is
/// carried over as far as the old file can still be read: the changes that wait for the server, the ledger of the
/// backup, which photos are kept offline, local smart albums, the people found on this device with their names, and the
/// features' settings. The old file is only moved,
/// never deleted (it goes with the account).
public enum DatabaseRecovery {
    static let logger = Logger(subsystem: "com.nextcloud.photos", category: "database")

    /// What a rebuild kept.
    public struct Outcome: Sendable, Equatable {
        /// Changes that wait to be sent to the server (or failed there).
        public var changes = 0
        /// Rows of the backup's ledger.
        public var backupEntries = 0
        /// Every table could be read to its end. False: some of the above may be missing.
        public var isComplete = true
        /// Where the damaged file is now.
        public var setAside: URL?
    }

    // MARK: Damage found while the app runs

    /// SQLite notices most damage when it reads the page, not when it opens the file. The next start then checks the
    /// file before it uses it (`checkIfSuspect`).
    public static func noteFailure(_ error: any Error, of url: URL) {
        guard let error = error as? DatabaseError, DatabaseProblem(error) == .damaged else { return }
        logger.error("the database is damaged: \(error.message ?? "-", privacy: .public)")
        try? Data().write(to: suspectMarker(url))
    }

    static func suspectMarker(_ url: URL) -> URL { url.appendingPathExtension("suspect") }

    /// Throws when a database that reported damage really is damaged. Costs nothing for all others.
    public static func checkIfSuspect(_ url: URL) throws {
        let marker = suspectMarker(url)
        guard FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) else { return }
        let queue = try DatabaseQueue(path: url.path(percentEncoded: false))
        let result = try queue.read { db in try String.fetchOne(db, sql: "PRAGMA quick_check(1)") }
        try queue.close()
        guard result == "ok" else { throw DatabaseError(resultCode: .SQLITE_CORRUPT, message: result) }
        try? FileManager.default.removeItem(at: marker)
    }

    // MARK: Rebuild

    /// Moves the database at `url` aside and creates a new one there with what can be salvaged. Nothing may have the
    /// database open. When this throws, the old file is back at its place.
    public static func rebuild(_ url: URL) throws -> Outcome {
        try rebuild(url, now: Date()) { url in try AccountDatabase(url: url) }
    }

    static func rebuild(_ url: URL, now: Date, open: (URL) throws -> AccountDatabase) throws -> Outcome {
        let stamp = now.formatted(
            .iso8601.year().month().day().time(includingFractionalSeconds: false).dateSeparator(.omitted).timeSeparator(.omitted))
        var aside = url.deletingLastPathComponent().appending(path: "library-damaged-\(stamp).sqlite")
        var attempt = 2
        while FileManager.default.fileExists(atPath: aside.path(percentEncoded: false)) {
            aside = url.deletingLastPathComponent().appending(path: "library-damaged-\(stamp)-\(attempt).sqlite")
            attempt += 1
        }
        try move(url, to: aside)
        var outcome = Outcome()
        do {
            let database = try open(url)
            outcome = try salvage(from: aside, into: database)
            try database.writer.close()
        } catch {
            // Not both: the half-made new file goes, the user's file comes back.
            for suffix in suffixes { try? FileManager.default.removeItem(at: sibling(url, suffix)) }
            try? move(aside, to: url)
            throw error
        }
        outcome.setAside = aside
        try? FileManager.default.removeItem(at: suspectMarker(url))
        logger.notice(
            "damaged database set aside; kept \(outcome.changes) changes and \(outcome.backupEntries) backup entries, complete: \(outcome.isComplete)"
        )
        return outcome
    }

    static let suffixes = ["", "-wal", "-shm"]

    static func sibling(_ url: URL, _ suffix: String) -> URL {
        url.deletingLastPathComponent().appending(path: url.lastPathComponent + suffix)
    }

    /// The database with its log: the log holds what was written last.
    static func move(_ url: URL, to target: URL) throws {
        for suffix in suffixes {
            let source = sibling(url, suffix)
            guard suffix.isEmpty || FileManager.default.fileExists(atPath: source.path(percentEncoded: false)) else { continue }
            try FileManager.default.moveItem(at: source, to: sibling(target, suffix))
        }
    }

    /// The tables only this device knows, in the order they are copied. Everything else comes from the server or is
    /// worked out again.
    static let tables = [
        "operation", "backupAsset", "offlinePin", "offlineFile", "smartOfflineFile", "smartAlbum", "familyDecision", "deviceMirror",
        "devicePerson", "deviceFace", "deviceFaceRejection", "deviceFaceScan",
    ]

    static func salvage(from old: URL, into database: AccountDatabase) throws -> Outcome {
        var outcome = Outcome()
        var configuration = Configuration()
        configuration.readonly = true
        let source: DatabaseQueue
        do {
            source = try DatabaseQueue(path: old.path(percentEncoded: false), configuration: configuration)
        } catch {
            // Not a database any more: there is nothing to read.
            logger.error("nothing could be read from the damaged database: \(error.localizedDescription, privacy: .public)")
            outcome.isComplete = false
            return outcome
        }
        defer { try? source.close() }
        for table in tables {
            let copied = try copy(table, from: source, into: database)
            outcome.isComplete = outcome.isComplete && copied.isComplete
            if table == "operation" { outcome.changes = copied.rows }
            if table == "backupAsset" { outcome.backupEntries = copied.rows }
        }
        // With the people found on this device goes what their prints are compared with.
        let keys = Set(AccountDatabase.settingKeys + [DeviceFaceStore.meanKey])
        let settings = read("syncState", from: source).rows.filter { row in (row["key"] as String?).map(keys.contains) ?? false }
        try database.writer.write { db in
            for row in settings { try insert(row, into: "syncState", db: db) }
        }
        return outcome
    }

    /// Copies the rows of a table that can be read, with the columns both databases have (the old one may be from before
    /// a migration).
    static func copy(_ table: String, from source: DatabaseQueue, into database: AccountDatabase) throws -> (rows: Int, isComplete: Bool) {
        let (rows, isComplete) = read(table, from: source)
        guard !rows.isEmpty else { return (0, isComplete) }
        let copied = try database.writer.write { db in
            var copied = 0
            for row in rows where try insert(row, into: table, db: db) { copied += 1 }
            if table == "operation" { try fillOperationFiles(db) }
            return copied
        }
        return (copied, isComplete)
    }

    /// Every row of a table that can be read: from the start up to the first damaged page, and when there is one, from the
    /// end back to it.
    static func read(_ table: String, from source: DatabaseQueue) -> (rows: [Row], isComplete: Bool) {
        var rows: [Row] = []
        var last: Int64?
        let exists = (try? source.read { db in try db.tableExists(table) }) ?? true
        guard exists else { return ([], true) }
        do {
            try source.read { db in
                let cursor = try Row.fetchCursor(db, sql: "SELECT rowid AS salvageRowID, * FROM \(table) ORDER BY rowid")
                while let row = try cursor.next() {
                    last = row["salvageRowID"]
                    rows.append(row.copy())
                }
            }
            return (rows, true)
        } catch {
            logger.error("\(table, privacy: .public): damaged after \(rows.count) rows: \(error.localizedDescription, privacy: .public)")
        }
        try? source.read { db in
            let cursor = try Row.fetchCursor(
                db, sql: "SELECT rowid AS salvageRowID, * FROM \(table) WHERE rowid > ? ORDER BY rowid DESC", arguments: [last ?? Int64.min]
            )
            while let row = try cursor.next() { rows.append(row.copy()) }
        }
        return (rows, false)
    }

    /// False when the row does not fit the table (a value the damage changed).
    @discardableResult
    static func insert(_ row: Row, into table: String, db: Database) throws -> Bool {
        let known = Set(try db.columns(in: table).map(\.name))
        let columns = row.columnNames.filter(known.contains)
        guard !columns.isEmpty else { return false }
        do {
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO \(table)(\(columns.map(\.quotedDatabaseIdentifier).joined(separator: ", ")))
                    VALUES (\(databaseQuestionMarks(count: columns.count)))
                    """, arguments: StatementArguments(columns.map { row[$0] as DatabaseValue }))
            return db.changesCount > 0
        } catch let error as DatabaseError where error.resultCode == .SQLITE_CONSTRAINT || error.resultCode == .SQLITE_MISMATCH {
            return false
        }
    }

    /// Operations from before their file was a column (`v3-outbox`).
    static func fillOperationFiles(_ db: Database) throws {
        for row in try Row.fetchAll(db, sql: "SELECT id, payload FROM operation WHERE fileId IS NULL") {
            guard let operation = try? JSONDecoder().decode(PendingOperation.self, from: Data((row["payload"] as String).utf8))
            else { continue }
            try db.execute(sql: "UPDATE operation SET fileId = ? WHERE id = ?", arguments: [operation.fileId, row["id"] as Int64])
        }
    }
}

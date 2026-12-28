// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import GRDB
import OSLog
import Photos
import PhotosModel
import PhotosNetworking
import PhotosStore

extension BackupEngine {
    // MARK: Ledger

    struct LedgerKey: Hashable, Codable {
        var localIdentifier: String
        var kind: String
    }

    func loadLedger() throws -> [LedgerKey: BackupLedgerEntry] {
        try database.writer.read { db in
            var map: [LedgerKey: BackupLedgerEntry] = [:]
            for entry in try BackupLedgerEntry.fetchAll(db) {
                map[LedgerKey(localIdentifier: entry.localIdentifier, kind: entry.resourceKind)] = entry
            }
            return map
        }
    }

    func ledgerEntries(of localIdentifier: String) throws -> [BackupLedgerEntry] {
        try database.writer.read { db in try BackupLedgerEntry.filter(Column("localIdentifier") == localIdentifier).fetchAll(db) }
    }

    /// Writes what a scan learnt, in one transaction:
    /// - `pending`: entries for new resources (with the resource, so later passes need not read it again);
    /// - `touched`: the new modification date of assets whose resources are all on the server;
    /// - `refreshed`: the resource of an entry that waits, as the library says it now (`modified`: the server is asked again);
    /// - `reopened`: a new edit of something on the server, which waits now;
    /// - `filesMatched`: resources the Files app uploaded.
    func prepareLedger(
        pending: [BackupResource], touched: [BackupResource], refreshed: [(resource: BackupResource, modified: Bool)] = [],
        reopened: [BackupResource] = [], filesMatched: [BackupResource] = []
    ) throws {
        guard !pending.isEmpty || !touched.isEmpty || !refreshed.isEmpty || !reopened.isEmpty || !filesMatched.isEmpty else { return }
        let updatedAt = now().timeIntervalSince1970
        let encoder = JSONEncoder()
        try database.writer.write { db in
            for resource in pending {
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO backupAsset(localIdentifier, resourceKind, state, attempts, assetCreatedAt, assetModifiedAt, updatedAt, resource,
                            byteSize)
                        VALUES (?, ?, ?, 0, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        resource.localIdentifier, resource.kind.rawValue, BackupItemState.pending.rawValue,
                        resource.createdAt.timeIntervalSince1970, resource.modifiedAt?.timeIntervalSince1970, updatedAt,
                        resource.json(encoder), resource.byteSize,
                    ])
            }
            for resource in touched {
                try db.execute(
                    sql: "UPDATE backupAsset SET assetModifiedAt = ? WHERE localIdentifier = ? AND resourceKind = ?",
                    arguments: [resource.modifiedAt?.timeIntervalSince1970, resource.localIdentifier, resource.kind.rawValue])
            }
            for (resource, modified) in refreshed {
                try db.execute(
                    sql: """
                        UPDATE backupAsset SET resource = ?, byteSize = ?, assetCreatedAt = ?, assetModifiedAt = ?,
                            checkedAt = CASE WHEN ? THEN NULL ELSE checkedAt END
                        WHERE localIdentifier = ? AND resourceKind = ?
                        """,
                    arguments: [
                        resource.json(encoder), resource.byteSize, resource.createdAt.timeIntervalSince1970,
                        resource.modifiedAt?.timeIntervalSince1970, modified, resource.localIdentifier, resource.kind.rawValue,
                    ])
            }
            for resource in reopened {
                // What is known about the copy on the server stays: the new edit replaces it (`BackupPolicy.action`).
                try db.execute(
                    sql: """
                        UPDATE backupAsset SET state = ?, resource = ?, byteSize = ?, assetCreatedAt = ?, assetModifiedAt = ?, checkedAt = NULL,
                            attempts = 0, lastError = NULL, updatedAt = ?
                        WHERE localIdentifier = ? AND resourceKind = ?
                        """,
                    arguments: [
                        BackupItemState.pending.rawValue, resource.json(encoder), resource.byteSize,
                        resource.createdAt.timeIntervalSince1970,
                        resource.modifiedAt?.timeIntervalSince1970, updatedAt, resource.localIdentifier, resource.kind.rawValue,
                    ])
            }
            for resource in filesMatched {
                try Self.record(db, resource, state: .matched, matchedBy: .filesLedger, updatedAt: updatedAt, encoder: encoder)
            }
        }
    }

    func record(
        _ resource: BackupResource, state: BackupItemState, matchedBy: MatchReason? = nil, serverPath: String? = nil,
        serverFileId: FileID? = nil,
        error: String? = nil
    ) throws {
        let updatedAt = now().timeIntervalSince1970
        let change = try database.writer.write { db in
            try Self.record(
                db, resource, state: state, matchedBy: matchedBy, serverPath: serverPath, serverFileId: serverFileId, error: error,
                updatedAt: updatedAt, encoder: JSONEncoder())
        }
        count([change])
    }

    /// Writes the result of one reconciliation batch in one transaction: the matches, and for the others that the
    /// server was asked now (`checkedAt`), so the next passes upload them without asking again.
    func recordCheck(matches: [Match], notFound: [BackupResource]) throws {
        guard !matches.isEmpty || !notFound.isEmpty else { return }
        let updatedAt = now().timeIntervalSince1970
        let encoder = JSONEncoder()
        let changes = try database.writer.write { db in
            let changes = try matches.map { match in
                try Self.record(
                    db, match.resource, state: .matched, matchedBy: match.reason, serverPath: match.candidate.path,
                    serverFileId: match.candidate.fileId, mountType: match.candidate.mountType, updatedAt: updatedAt, encoder: encoder)
            }
            for resource in notFound {
                try db.execute(
                    sql: "UPDATE backupAsset SET checkedAt = ? WHERE localIdentifier = ? AND resourceKind = ?",
                    arguments: [updatedAt, resource.localIdentifier, resource.kind.rawValue])
            }
            return changes
        }
        count(changes)
    }

    /// Writes the result for one resource; returns its entry before and after, for the counts.
    @discardableResult
    private static func record(
        _ db: Database, _ resource: BackupResource, state: BackupItemState, matchedBy: MatchReason? = nil, serverPath: String? = nil,
        serverFileId: FileID? = nil, mountType: String? = nil, error: String? = nil, updatedAt: Double, encoder: JSONEncoder
    ) throws -> LedgerChange {
        let previous = try BackupLedgerEntry.fetchOne(
            db, key: ["localIdentifier": resource.localIdentifier, "resourceKind": resource.kind.rawValue])
        // A failure keeps what is known about the copy on the server; a success starts the retry count again.
        let failed = state == .failed
        let complete = state == .uploaded || state == .matched
        var entry = BackupLedgerEntry(
            localIdentifier: resource.localIdentifier, resourceKind: resource.kind.rawValue,
            fingerprint: failed ? previous?.fingerprint : resource.sizeFingerprint, state: state.rawValue,
            serverPath: serverPath ?? previous?.serverPath, serverFileId: serverFileId ?? previous?.serverFileId, serverEtag: nil,
            matchedBy: matchedBy?.rawValue ?? previous?.matchedBy, attempts: failed ? (previous?.attempts ?? 0) + 1 : 0,
            lastError: error, assetCreatedAt: resource.createdAt.timeIntervalSince1970,
            assetModifiedAt: resource.modifiedAt?.timeIntervalSince1970, updatedAt: updatedAt, byteSize: resource.byteSize,
            mountType: complete ? mountType : previous?.mountType)
        // What still waits keeps its resource and when the server was asked about it.
        if !complete {
            entry.resource = resource.json(encoder)
            entry.checkedAt = previous?.checkedAt
        }
        try entry.upsert(db)
        return LedgerChange(before: previous, after: entry)
    }

    // MARK: Counts

    /// One entry before and after a result was recorded.
    struct LedgerChange {
        var before: BackupLedgerEntry?
        var after: BackupLedgerEntry
    }

    /// The ledger's counts by state, and the size of what waits.
    struct LedgerCounts: Equatable {
        var states: [String: Int] = [:]
        var pendingBytes: Int64 = 0

        mutating func apply(_ change: LedgerChange) {
            add(change.before, -1)
            add(change.after, 1)
        }

        private mutating func add(_ entry: BackupLedgerEntry?, _ sign: Int) {
            guard let entry else { return }
            states[entry.state, default: 0] += sign
            if entry.state == BackupItemState.pending.rawValue { pendingBytes += Int64(sign) * (entry.byteSize ?? 0) }
        }

        subscript(state: BackupItemState) -> Int { states[state.rawValue] ?? 0 }
    }

    /// Keeps the status's counts current with what was just recorded, without counting the ledger again: with every file
    /// of a large first backup that was its whole length each time.
    private func count(_ changes: [LedgerChange]) {
        guard var counts else {
            try? refreshCounts()
            return
        }
        for change in changes { counts.apply(change) }
        self.counts = counts
        let failed = BackupItemState.failed.rawValue
        if let failure = changes.last(where: { $0.after.state == failed && $0.after.lastError != nil }) {
            status.lastFailure = failure.after.lastError
        } else if changes.contains(where: { $0.before?.state == failed }) {
            // One failure less: the most recent of the others, when there are any.
            status.lastFailure = counts[.failed] == 0 ? nil : try? database.writer.read { db in try Self.lastFailure(db) }
        }
        showCounts(counts)
    }

    private static func lastFailure(_ db: Database) throws -> String? {
        try String.fetchOne(
            db, sql: "SELECT lastError FROM backupAsset WHERE state = ? AND lastError IS NOT NULL ORDER BY updatedAt DESC LIMIT 1",
            arguments: [BackupItemState.failed.rawValue])
    }

    /// The counts of the status are those of the ledger: what failed stays "failed" (and not "up to date") until it is
    /// uploaded, also across passes that do not touch it because it waits for its next attempt.
    ///
    /// Reads the whole ledger's counts: after a scan and at the end of a pass (the background-upload extension writes the
    /// ledger too), not after every file (`count`).
    func refreshCounts() throws {
        let (counts, lastFailure) = try database.writer.read { db in
            var counts = LedgerCounts()
            // From the index on state and size alone. The sizes are for "1.2 GB left" (SPEC §15.4).
            for row in try Row.fetchAll(db, sql: "SELECT state, count(*) AS n, sum(byteSize) AS bytes FROM backupAsset GROUP BY state") {
                let state: String = row["state"]
                counts.states[state] = row["n"]
                if state == BackupItemState.pending.rawValue { counts.pendingBytes = row["bytes"] ?? 0 }
            }
            return (counts, try Self.lastFailure(db))
        }
        ledgerCountReads += 1
        self.counts = counts
        status.lastFailure = lastFailure
        showCounts(counts)
    }

    private func showCounts(_ counts: LedgerCounts) {
        status.uploaded = counts[.uploaded]
        status.matched = counts[.matched]
        status.failed = counts[.failed]
        status.pending = counts[.pending]
        status.skipped = counts[.skipped]
        status.pendingBytes = counts.pendingBytes
    }

    /// Removes entries of resources that are no longer there to upload (the photo was deleted on the device, the options
    /// no longer select it, an edit was reverted), and returns their keys. They were never uploaded, and nothing would
    /// ever change them again: the backup could not become "up to date". Entries of what is on the server stay.
    ///
    /// - Parameters:
    ///   - checked: the assets the scan looked at; nil: the whole library.
    ///   - seen: the assets of those that are there and selected.
    ///   - read: the assets whose resources were read; `found` are their resources.
    @discardableResult
    func removeStaleEntries(
        ledger: [LedgerKey: BackupLedgerEntry], checked: Set<String>?, seen: Set<String>, read: Set<String>, found: Set<LedgerKey>
    ) throws -> Set<LedgerKey> {
        let handedOver = Set(journal?.handedOverResources.map { LedgerKey($0) } ?? [])
            .union(UploadJobJournal.claims(at: uploadJobs).keys)
        var stale = Set<LedgerKey>()
        for (key, entry) in ledger where !BackupPolicy.isComplete(entry) && !handedOver.contains(key) {
            let id = key.localIdentifier
            let gone = !seen.contains(id) && (checked?.contains(id) ?? true)
            if gone || (read.contains(id) && !found.contains(key)) { stale.insert(key) }
        }
        guard !stale.isEmpty else { return [] }
        try database.writer.write { db in
            for key in stale {
                try db.execute(
                    sql: "DELETE FROM backupAsset WHERE localIdentifier = ? AND resourceKind = ?",
                    arguments: [key.localIdentifier, key.kind])
            }
        }
        return stale
    }

    // MARK: Whose storage a match is in

    /// Earlier versions counted a photo as backed up when its copy was in somebody else's storage: a received share, a
    /// group folder, an external storage. Such a match is taken back, so the photo gets a copy of the user's own
    /// (`RemoteCandidate.isUsersCopy`). Whose storage a file is in comes from the local index, for what that does not know
    /// from the server; entries whose storage is known are not looked at again.
    func recheckMatches(settings: BackupSettings) async {
        do {
            let unknown = try await database.writer.write { db in
                try db.execute(
                    sql: """
                        UPDATE backupAsset SET mountType = (SELECT media.mountType FROM media WHERE media.fileId = serverFileId)
                        WHERE state = ? AND mountType IS NULL AND serverFileId IN (SELECT fileId FROM media WHERE mountType != ?)
                        """,
                    arguments: [BackupItemState.uploaded.rawValue, MediaItem.collectionChildMountType])
                return try BackupLedgerEntry.filter(
                    Column("state") == BackupItemState.matched.rawValue && Column("mountType") == nil && Column("serverFileId") != nil
                ).fetchAll(db)
            }
            // A few hundred at a time: an interrupted check goes on where it stopped.
            guard !unknown.isEmpty else { return }
            let foreignFolder = try await foreignBackupFolder(settings)
            for start in stride(from: 0, to: unknown.count, by: 500) {
                try Task.checkCancellation()
                try await recheck(Array(unknown[start..<min(start + 500, unknown.count)]), foreignFolder: foreignFolder)
            }
        } catch {
            // The next pass asks again. Until then nothing depends on it: free up asks the server itself.
            logger.info("backup: whose storage the matches are in is not known yet: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func recheck(_ entries: [BackupLedgerEntry], foreignFolder: String?) async throws {
        let ids = Array(Set(entries.compactMap(\.serverFileId)))
        var mounts = try await database.writer.read { db in
            let rows = try Row.fetchAll(
                db,
                sql:
                    "SELECT fileId, mountType FROM media WHERE mountType != ? AND fileId IN (\(ids.map(String.init).joined(separator: ",")))",
                arguments: [MediaItem.collectionChildMountType])
            return Dictionary(uniqueKeysWithValues: rows.map { row in (row["fileId"] as FileID, row["mountType"] as String) })
        }
        let missing = ids.filter { mounts[$0] == nil }
        if !missing.isEmpty { mounts.merge(try await remote.mountTypes(of: missing)) { first, _ in first } }
        let known = mounts
        let updatedAt = now().timeIntervalSince1970
        let reopened = try await database.writer.write { db in
            var reopened = 0
            for entry in entries {
                guard let fileId = entry.serverFileId, let path = entry.serverPath else { continue }
                // Not on the server any more: nothing to take back, and nothing free up would remove.
                let mount = known[fileId] ?? ""
                let candidate = RemoteCandidate(
                    fileId: fileId, path: path, kind: .image, size: 0, capturedAt: nil, modifiedAt: .distantPast, mountType: mount)
                if candidate.isUsersCopy(foreignFolder: foreignFolder) {
                    try db.execute(
                        sql: "UPDATE backupAsset SET mountType = ? WHERE localIdentifier = ? AND resourceKind = ? AND serverFileId = ?",
                        arguments: [mount, entry.localIdentifier, entry.resourceKind, fileId])
                } else {
                    // As if it had never been looked at: its asset is read and the server is asked again.
                    try db.execute(
                        sql: """
                            UPDATE backupAsset SET state = ?, serverPath = NULL, serverFileId = NULL, matchedBy = NULL, checkedAt = NULL,
                                resource = NULL, updatedAt = ?
                            WHERE localIdentifier = ? AND resourceKind = ? AND serverFileId = ?
                            """,
                        arguments: [BackupItemState.pending.rawValue, updatedAt, entry.localIdentifier, entry.resourceKind, fileId])
                    reopened += 1
                }
            }
            return reopened
        }
        if reopened > 0 {
            logger.notice("backup: \(reopened, privacy: .public) matches were in somebody else's storage and are looked for again")
        }
    }

    /// Ledger entries for the details list.
    public func entries(limit: Int = 500) throws -> [BackupLedgerEntry] {
        try database.writer.read { db in try BackupLedgerEntry.order(Column("updatedAt").desc).limit(limit).fetchAll(db) }
    }

    /// Resources whose upload failed, the most recent failure first.
    public func failedEntries(limit: Int = 500) throws -> [BackupLedgerEntry] {
        try database.writer.read { db in
            try BackupLedgerEntry.filter(Column("state") == BackupItemState.failed.rawValue).order(Column("updatedAt").desc).limit(limit)
                .fetchAll(db)
        }
    }

    /// Lets the user force-upload a resource that was matched (SPEC §7.18.4): the next run uploads it without asking the
    /// matcher again (which would only find the same server file once more).
    public func forgetMatch(localIdentifier: String, kind: String) throws {
        let updatedAt = now().timeIntervalSince1970
        try database.writer.write { db in
            try db.execute(
                sql: """
                    UPDATE backupAsset SET state = ?, matchedBy = ?, attempts = 0, lastError = NULL, updatedAt = ?
                    WHERE localIdentifier = ? AND resourceKind = ?
                    """,
                arguments: [BackupItemState.pending.rawValue, MatchReason.user.rawValue, updatedAt, localIdentifier, kind])
        }
    }

    public func reset() throws {
        try database.writer.write { db in try db.execute(sql: "DELETE FROM backupAsset") }
        try database.setSyncValue(Self.scanSignatureKey, nil)
        try database.setSyncValue(Self.scanStateKey, nil)
        try database.setSyncValue(Self.passStopsKey, nil)
        cancelBackgroundUploads()
        resume = nil
        counts = nil
        status = BackupStatus()
    }
}

extension BackupEngine.LedgerKey {
    init(_ resource: BackupResource) {
        self.init(localIdentifier: resource.localIdentifier, kind: resource.kind.rawValue)
    }
}

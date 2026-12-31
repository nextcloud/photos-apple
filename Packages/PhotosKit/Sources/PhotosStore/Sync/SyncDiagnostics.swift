// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB

/// Privacy-safe numbers and cursors of the sync, read from the account database's `syncState` for diagnostics (P0.4).
///
/// The values hold no account data, paths or media contents: counts, timestamps and the short failure category.
public struct SyncDiagnostics: Sendable, Equatable {
    public var initialComplete: Bool
    public var initialCaptureDone: Bool
    public var initialCursor: Double?
    public var reconcileWalk: String?
    public var reconcileCursor: String?
    public var reconcileChecked: Int?
    public var reconcileKnown: Int?
    public var retrieved: Int
    public var persisted: Int
    public var skipped: Int
    public var indexedItems: Int
    public var failedBatches: Int
    public var lastFailure: String?
    public var lastFailureAt: Date?
    public var lastSync: Date?
    public var oldestIndexed: Date?
    public var newestIndexed: Date?

    /// True until capture paging and the full reconcile that follows it both finished.
    public var isBackfillActive: Bool { !initialComplete }
    /// The current cursor while a backfill runs (capture seconds before the reconcile walk, then modification seconds).
    public var backfillCursor: String? {
        if let initialCursor { return String(initialCursor) }
        return reconcileCursor
    }

    /// Reads the sync state and the indexed date range in one database read.
    public static func read(from database: AccountDatabase) throws -> SyncDiagnostics {
        try database.writer.read { db in
            var values: [String: String] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT key, value FROM syncState") {
                guard let key: String = row["key"], let value: String = row["value"] else { continue }
                values[key] = value
            }
            var oldest: Double?
            var newest: Double?
            var indexed = 0
            if let row = try Row.fetchOne(
                db,
                sql:
                    "SELECT COUNT(*) AS count, MIN(\(LibraryStore.timestamp)) AS oldest, MAX(\(LibraryStore.timestamp)) AS newest FROM media WHERE \(LibraryStore.visible)"
            ) {
                oldest = row["oldest"]
                newest = row["newest"]
                indexed = row["count"]
            }
            return SyncDiagnostics(
                initialComplete: values[SyncEngine.Key.initialComplete] == "1",
                initialCaptureDone: values[SyncEngine.Key.initialCaptureDone] == "1",
                initialCursor: values[SyncEngine.Key.initialCursor].flatMap(Double.init),
                reconcileWalk: values[SyncEngine.Key.reconcileWalk],
                reconcileCursor: values[SyncEngine.Key.reconcileCursor],
                reconcileChecked: values[SyncEngine.Key.reconcileChecked].flatMap(Int.init),
                reconcileKnown: values[SyncEngine.Key.reconcileKnown].flatMap(Int.init),
                retrieved: values[SyncEngine.Key.retrievedCount].flatMap(Int.init) ?? 0,
                persisted: values[SyncEngine.Key.persistedCount].flatMap(Int.init) ?? 0,
                skipped: values[SyncEngine.Key.skippedCount].flatMap(Int.init) ?? 0,
                indexedItems: indexed,
                failedBatches: values[SyncEngine.Key.failedBatches].flatMap(Int.init) ?? 0,
                lastFailure: values[SyncEngine.Key.lastFailureKind],
                lastFailureAt: values[SyncEngine.Key.lastFailureAt].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) },
                lastSync: values[SyncEngine.Key.lastDeltaSync].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) },
                oldestIndexed: oldest.map { Date(timeIntervalSince1970: $0) },
                newestIndexed: newest.map { Date(timeIntervalSince1970: $0) }
            )
        }
    }
}

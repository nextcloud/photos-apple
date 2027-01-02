// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import PhotosDomain
import PhotosModel

/// The stacks of the Library's timeline, worked out off the main actor: leader tile -> every member (leader first),
/// and which leaders are bursts. Hidden members never become tiles.
public struct TimelineStackPlan: Sendable, Equatable {
    public var members: [FileID: [FileID]] = [:]
    public var bursts: Set<FileID> = []
    public var hidden: Set<FileID> = []

    public init(members: [FileID: [FileID]] = [:], bursts: Set<FileID> = [], hidden: Set<FileID> = []) {
        self.members = members
        self.bursts = bursts
        self.hidden = hidden
    }

    public var isEmpty: Bool { members.isEmpty }

    /// Applies the plan to timeline rows (newest first, the order the observation delivers). Stack metadata lives on
    /// the leader rows; hidden members are removed. Returns `rows` unchanged when the plan is empty.
    public func apply(to rows: [TimelineRow]) -> [TimelineRow] {
        guard !members.isEmpty else { return rows }
        var result: [TimelineRow] = []
        result.reserveCapacity(rows.count - hidden.count)
        for var row in rows where !hidden.contains(row.fileId) {
            if let stack = members[row.fileId] {
                row.stack = stack
                row.stackIsBurst = bursts.contains(row.fileId)
            }
            result.append(row)
        }
        return result
    }
}

/// A change of the lightweight timeline observation: a full first result or replacement, or a small patch with the rows
/// that now match and the ids that no longer do.
public enum TimelineObservation: Sendable {
    case replace([TimelineRow])
    case patch(changed: [TimelineRow], removed: Set<FileID>)
}

/// The candidate fields of `TimelineStacks`; no preview metadata or tags are loaded.
private struct TimelineStackCandidate: CopyStackCandidate, Sendable {
    var fileId: FileID
    var name: String
    var directory: String
    var timestamp: Date
    var mimeType: String
    var isVideo: Bool
    var hasPreview: Bool
    var isFavorite: Bool
    var burstIdentifier: String? = nil
}

extension LibraryStore {
    /// All visible rows of a filter as lightweight timeline rows, newest first (the launch prefetch's read).
    public func fetchTimelineRows(
        _ filter: MediaFilter = .all, excludedFolders: [String] = [], culling: CullingFilter = .all
    ) async throws -> [TimelineRow] {
        let (sql, arguments) = Self.sql(
            for: filter, excludedPrefixes: excludedFolders, columns: Self.timelineColumns, culling: culling, scope: scope)
        return try await database.writer.read { db in try Self.fetchTimeline(db, sql: sql, arguments: arguments) }
    }

    /// Lightweight rows of specific ids (for rows that become visible after a stack plan changes), newest first.
    public func fetchTimelineRows(
        ids: Set<FileID>, filter: MediaFilter = .all, excludedFolders: [String] = [], culling: CullingFilter = .all
    ) async throws -> [TimelineRow] {
        guard !ids.isEmpty else { return [] }
        let (sql, arguments) = Self.sql(
            for: filter, excludedPrefixes: excludedFolders, columns: Self.timelineColumns, culling: culling, among: ids, scope: scope)
        return try await database.writer.read { db in try Self.fetchTimeline(db, sql: sql, arguments: arguments) }
    }

    /// Live updates of the timeline that tell small changes apart from full results, so the grid can update its model
    /// incrementally instead of rebuilding a million rows for one favourite. Coalescing works like `observeTimeline`.
    public func observeTimelineUpdates(
        _ filter: MediaFilter = .all, excludedFolders: [String] = [], culling: CullingFilter = .all,
        coalescing interval: Duration = .milliseconds(300)
    ) -> AsyncThrowingStream<TimelineObservation, any Error> {
        let writer = database.writer
        let scope = scope
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let (changes, changed) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let (sql, arguments) = Self.sql(
                for: filter, excludedPrefixes: excludedFolders, columns: Self.timelineColumns, culling: culling, scope: scope)
            let task = Task {
                do {
                    let region = try await writer.read { db in
                        try SQLRequest<Row>(sql: sql, arguments: arguments).databaseRegion(db)
                    }
                    let observer = RowChangeObserver(region: region) { changed.yield() }
                    try await writer.writeWithoutTransaction { db in db.add(transactionObserver: observer) }
                    defer { writer.asyncWriteWithoutTransaction { db in db.remove(transactionObserver: observer) } }
                    var last = try await writer.read { db in
                        try Self.fetchTimeline(db, sql: sql, arguments: arguments)
                    }
                    var fetchedAt = ContinuousClock.now
                    var recent: [ContinuousClock.Instant] = []
                    continuation.yield(.replace(last))
                    for await _ in changes {
                        let busy = recent.count >= Self.busyRefetches && ContinuousClock.now - recent[0] < Self.busyWindow
                        let wait = (busy ? max(interval, Self.busyInterval) : interval) - (ContinuousClock.now - fetchedAt)
                        if wait > .zero { try await Task.sleep(for: wait) }
                        try Task.checkCancellation()
                        switch observer.take() {
                        case .none:
                            continue
                        case .media(let ids):
                            let (narrow, narrowArguments) = Self.sql(
                                for: filter, excludedPrefixes: excludedFolders, columns: Self.timelineColumns, culling: culling,
                                among: ids, scope: scope)
                            let current = try await writer.read { db in
                                try Self.fetchTimeline(db, sql: narrow, arguments: narrowArguments)
                            }
                            guard let updated = RowPatch.apply(last, changed: ids, current: current) else { continue }
                            last = updated
                            let currentIDs = Set(current.map(\.fileId))
                            let removed = ids.subtracting(currentIDs)
                            let changedRows = current
                            fetchedAt = .now
                            recent.append(fetchedAt)
                            if recent.count > Self.busyRefetches { recent.removeFirst(recent.count - Self.busyRefetches) }
                            continuation.yield(.patch(changed: changedRows, removed: removed))
                        case .everything:
                            let rows = try await writer.read { db in
                                try Self.fetchTimeline(db, sql: sql, arguments: arguments)
                            }
                            fetchedAt = .now
                            recent.append(fetchedAt)
                            if recent.count > Self.busyRefetches { recent.removeFirst(recent.count - Self.busyRefetches) }
                            guard rows != last else { continue }
                            last = rows
                            continuation.yield(.replace(rows))
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                changed.finish()
            }
        }
    }

    /// The copy/burst stacks of a filter, newest-first queries like the timeline. Reads names and folders once off the
    /// main actor and returns only the small stack plan; no detailed `GridMedia` values are kept.
    public func timelineStackPlan(
        filter: MediaFilter = .all, excludedFolders: [String] = [], culling: CullingFilter = .all, evidence: (any BurstEvidence)? = nil
    ) async throws -> TimelineStackPlan {
        let candidates = try await database.writer.read { db in
            try Self.timelineStackCandidates(
                db, filter: filter, excludedFolders: excludedFolders, culling: culling, scope: scope)
        }
        // StoredBurstEvidence opens its own small database reads for sketches and best-shot signals.
        // Classify only after releasing the reader; DatabasePool.read is not reentrant.
        return Self.classifyTimelineStacks(candidates, evidence: evidence)
    }

    private static func timelineStackCandidates(
        _ db: Database, filter: MediaFilter, excludedFolders: [String], culling: CullingFilter, scope: LibraryScopeFilter
    ) throws -> [TimelineStackCandidate] {
        let columns =
            "media.fileId, media.name, media.path, media.mimeType, media.kind, media.hasPreview, \(timestamp) AS timestamp, media.isFavorite"
        let (sql, arguments) = Self.sql(
            for: filter, excludedPrefixes: excludedFolders, columns: columns, culling: culling, scope: scope)
        var candidates: [TimelineStackCandidate] = []
        let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
        while let row = try rows.next() {
            let path: String = row[2]
            candidates.append(
                TimelineStackCandidate(
                    fileId: row[0], name: row[1], directory: GridMedia.directory(of: path),
                    timestamp: Date(timeIntervalSince1970: row[6] ?? 0),
                    mimeType: row[3], isVideo: (row[4] as String) == MediaKind.video.rawValue, hasPreview: row[5], isFavorite: row[7]))
        }
        return candidates
    }

    private static func classifyTimelineStacks(
        _ candidates: [TimelineStackCandidate], evidence: (any BurstEvidence)?
    ) -> TimelineStackPlan {
        guard !candidates.isEmpty else { return TimelineStackPlan() }
        let stacks = TimelineStacks.classified(candidates, evidence: evidence)
        guard !stacks.isEmpty else { return TimelineStackPlan() }
        var plan = TimelineStackPlan()
        for stack in stacks {
            guard let leaderIndex = stack.members.first else { continue }
            let leader = candidates[leaderIndex].fileId
            plan.members[leader] = stack.members.map { candidates[$0].fileId }
            if stack.isBurst { plan.bursts.insert(leader) }
            for index in stack.members where index != leaderIndex { plan.hidden.insert(candidates[index].fileId) }
        }
        return plan
    }
}

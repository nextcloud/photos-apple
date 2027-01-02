// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import PhotosModel
import Synchronization

/// Counts the committed transactions that changed what is worked out from the whole library: the photos themselves, who
/// is in them and what this device recognised (`AccountDatabase.libraryRevision`).
///
/// `@unchecked Sendable`: the callbacks only run on the database's writer queue, one after the other; `isChanged` is only
/// used there. The count is atomic.
final class LibraryRevisionObserver: TransactionObserver, @unchecked Sendable {
    static let tables: Set<String> = ["media", "personItem", "visionLabel"]

    private let count = Atomic<Int>(0)
    private var isChanged = false

    var revision: Int { count.load(ordering: .relaxed) }

    func bump() { count.add(1, ordering: .relaxed) }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        switch eventKind {
        case .insert(let table), .delete(let table): Self.tables.contains(table)
        case .update(let table, _): Self.tables.contains(table)
        }
    }

    func databaseDidChange(with event: DatabaseEvent) {
        isChanged = true
        stopObservingDatabaseChangesUntilNextTransaction()
    }

    func databaseDidCommit(_ db: Database) {
        if isChanged { bump() }
        isChanged = false
    }

    func databaseDidRollback(_ db: Database) { isChanged = false }
}

/// Which rows of a `media` query changed since they were last read.
enum RowChanges: Equatable, Sendable {
    case none
    /// Only these rows of `media` were inserted, updated or deleted.
    case media(Set<FileID>)
    /// Another table the query reads changed (an album's photos, a rating), or so many rows that reading them one by one
    /// is no better.
    case everything
}

/// Collects the rows a query has to read again, so that one favourite does not read the whole library.
///
/// `@unchecked Sendable`: the callbacks only run on the database's writer queue, one after the other; `rows`,
/// `isEverything` and `isReadByTable` are only used there. What was committed is behind a lock.
final class RowChangeObserver: TransactionObserver, @unchecked Sendable {
    /// More changed rows than this are read with the whole query. A batch of 10 000 changes stays incremental.
    static let most = 20_000

    private let region: DatabaseRegion
    private let onCommit: @Sendable () -> Void
    private let committed = Mutex<RowChanges>(.none)
    /// What the open transaction changed.
    private var rows = Set<FileID>()
    private var isEverything = false
    private var isReadByTable: [String: Bool] = [:]

    /// - Parameter region: what the query reads (`SQLRequest.databaseRegion`).
    init(region: DatabaseRegion, onCommit: @escaping @Sendable () -> Void) {
        self.region = region
        self.onCommit = onCommit
    }

    /// The changes since the last call. Call it before reading: what is committed in between is read, and reported again.
    func take() -> RowChanges {
        committed.withLock { changes in
            defer { changes = .none }
            return changes
        }
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { region.isModified(byEventsOfKind: eventKind) }

    func databaseDidChange(with event: DatabaseEvent) {
        // The triggers on `media` write the search index within the same statement: those events arrive here too and do
        // not concern the query. (`DatabaseRegion.isModified(by:)` would say they do.)
        guard isRead(event.tableName) else { return }
        // `fileId` is the primary key, which makes it the row id.
        if event.tableName == "media" { rows.insert(event.rowID) }
        guard event.tableName != "media" || rows.count > Self.most else { return }
        isEverything = true
        stopObservingDatabaseChangesUntilNextTransaction()
    }

    func databaseDidCommit(_ db: Database) {
        let changes: RowChanges = isEverything ? .everything : rows.isEmpty ? .none : .media(rows)
        reset()
        guard changes != .none else { return }
        committed.withLock { $0 = Self.merge($0, changes) }
        onCommit()
    }

    func databaseDidRollback(_ db: Database) { reset() }

    private func reset() {
        rows = []
        isEverything = false
    }

    private func isRead(_ table: String) -> Bool {
        if let known = isReadByTable[table] { return known }
        let isRead = region.isModified(byEventsOfKind: .insert(tableName: table))
        isReadByTable[table] = isRead
        return isRead
    }

    static func merge(_ first: RowChanges, _ second: RowChanges) -> RowChanges {
        switch (first, second) {
        case (.none, let other), (let other, .none): return other
        case (.everything, _), (_, .everything): return .everything
        case (.media(let some), .media(let more)):
            let all = some.union(more)
            return all.count > most ? .everything : .media(all)
        }
    }
}

/// A row of a grid or timeline query: they are listed newest first (`LibraryStore.displayOrder`).
protocol DisplayOrderedRow: Sendable, Equatable {
    var fileId: FileID { get }
    var timestamp: Date { get }
}

extension GridMedia: DisplayOrderedRow {}
extension TimelineRow: DisplayOrderedRow {}

/// Brings the rows of a query up to date from the ones that changed.
enum RowPatch {
    /// - Parameters:
    ///   - rows: what the query gave before, in display order.
    ///   - changed: the rows that were written since.
    ///   - current: what the query gives now for `changed`, in display order; a row that is missing is not listed anymore.
    /// - Returns: what the query gives now; nil when nothing the rows show is different.
    static func apply<Item: DisplayOrderedRow>(_ rows: [Item], changed: Set<FileID>, current: [Item]) -> [Item]? {
        var fresh = Dictionary(current.map { ($0.fileId, $0) }, uniquingKeysWith: { first, _ in first })
        // The places of the changed rows, found in one pass over the ids.
        var inPlace: [(Int, Item)] = []
        var gone = Set<Int>()
        for index in rows.indices where changed.contains(rows[index].fileId) {
            guard let item = fresh[rows[index].fileId], item.timestamp == rows[index].timestamp else {
                gone.insert(index)
                continue
            }
            fresh[item.fileId] = nil
            if item != rows[index] { inPlace.append((index, item)) }
        }
        if gone.isEmpty && fresh.isEmpty {
            guard !inPlace.isEmpty else { return nil }
            var result = rows
            for (index, item) in inPlace { result[index] = item }
            return result
        }
        let replaced = Dictionary(inPlace, uniquingKeysWith: { first, _ in first })
        // `current` is in display order, and so is what is left of it.
        var arriving = current.filter { fresh[$0.fileId] != nil }[...]
        var result: [Item] = []
        result.reserveCapacity(rows.count + arriving.count)
        for index in rows.indices where !gone.contains(index) {
            while let next = arriving.first, isBefore(next, rows[index]) {
                result.append(next)
                arriving = arriving.dropFirst()
            }
            result.append(replaced[index] ?? rows[index])
        }
        result.append(contentsOf: arriving)
        return result
    }

    static func isBefore<Item: DisplayOrderedRow>(_ first: Item, _ second: Item) -> Bool {
        first.timestamp != second.timestamp ? first.timestamp > second.timestamp : first.fileId > second.fileId
    }
}

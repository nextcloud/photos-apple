// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import PhotosDomain
import PhotosModel

extension LibraryStore {
    // MARK: Memories

    /// On this day, trips and the year in review, from purpose-built queries (SPEC §7.12).
    public func memories(onlyOnThisDay: Bool = false, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current)
        async throws -> MemoriesSnapshot
    {
        try await database.writer.read { db in
            var snapshot = MemoriesSnapshot()
            snapshot.onThisDay = Memories.onThisDay(
                try onThisDayCandidates(db, now: now, calendar: calendar), now: now, calendar: calendar)
            guard !onlyOnThisDay else {
                try Self.chooseCovers(&snapshot, db)
                return snapshot
            }
            snapshot.trips = Memories.trips(try tripCandidates(db), locale: locale)
            snapshot.recap = Memories.yearRecap(try recapCandidates(db, calendar: calendar), calendar: calendar)
            // Covers by what this device found out about the photos (SPEC §21.4).
            try Self.chooseCovers(&snapshot, db)
            return snapshot
        }
    }

    static func memoryItems(_ db: Database, sql: String, arguments: StatementArguments = [], into result: inout [MemoryItem]) throws {
        let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
        while let row = try rows.next() {
            result.append(
                MemoryItem(fileId: row[0], timestamp: Date(timeIntervalSince1970: row[1] ?? 0), isFavorite: row[2], place: row[3]))
        }
    }

    /// The items taken in a range of time (two arguments).
    var inTimeRange: String { "\(visible) AND \(Self.timestamp) >= ? AND \(Self.timestamp) < ?" }

    /// The items inside the on-this-day windows: twenty short ranges of the timeline index.
    func onThisDayCandidates(_ db: Database, now: Date, calendar: Calendar) throws -> [MemoryItem] {
        var result: [MemoryItem] = []
        for window in Memories.onThisDayWindows(now: now, calendar: calendar) {
            try Self.memoryItems(
                db, sql: "SELECT media.fileId, \(Self.timestamp), media.isFavorite, NULL FROM media WHERE \(inTimeRange)",
                arguments: [window.range.lowerBound.timeIntervalSince1970, window.range.upperBound.timeIntervalSince1970], into: &result)
        }
        return result
    }

    /// Trips are runs of items with gaps of at most `Memories.tripGap` and at least `Memories.tripMinimum` items. The
    /// timeline index is streamed in order and clusters are formed on the fly; unqualified runs and a whole-library
    /// sort are skipped, so a million items no longer need a SQL window sort or temporary array of all rows.
    func tripCandidates(_ db: Database) throws -> [MemoryItem] {
        var result: [MemoryItem] = []
        let sql =
            "SELECT media.fileId, \(Self.timestamp), media.isFavorite, media.place FROM media WHERE \(visible) ORDER BY \(Self.timestamp), media.fileId"
        var cluster: [MemoryItem] = []
        var previous: Double?
        func flush() {
            if cluster.count >= Memories.tripMinimum { result.append(contentsOf: cluster) }
            cluster.removeAll(keepingCapacity: true)
        }
        let rows = try Row.fetchCursor(db, sql: sql)
        while let row = try rows.next() {
            let timestamp: Double = row[1] ?? 0
            if let previous, timestamp - previous > Memories.tripGap { flush() }
            previous = timestamp
            cluster.append(
                MemoryItem(fileId: row[0], timestamp: Date(timeIntervalSince1970: timestamp), isFavorite: row[2], place: row[3]))
        }
        flush()
        return result
    }

    /// The items of the newest year that has enough photos for a recap; years are counted in the timeline index.
    func recapCandidates(_ db: Database, calendar: Calendar) throws -> [MemoryItem] {
        func edge(_ direction: String) throws -> Double? {
            try Double.fetchOne(
                db, sql: "SELECT \(Self.timestamp) FROM media WHERE \(visible) ORDER BY \(Self.timestamp) \(direction) LIMIT 1")
        }
        guard let newest = try edge("DESC"), let oldest = try edge("ASC") else { return [] }
        let firstYear = calendar.component(.year, from: Date(timeIntervalSince1970: oldest))
        var year = calendar.component(.year, from: Date(timeIntervalSince1970: newest))
        while year >= firstYear {
            defer { year -= 1 }
            guard let start = calendar.date(from: DateComponents(year: year)), let end = calendar.date(from: DateComponents(year: year + 1))
            else { continue }
            let range: StatementArguments = [start.timeIntervalSince1970, end.timeIntervalSince1970]
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM media WHERE \(inTimeRange)", arguments: range) ?? 0
            if count >= Memories.recapMinimum {
                var result: [MemoryItem] = []
                try Self.memoryItems(
                    db, sql: "SELECT media.fileId, \(Self.timestamp), media.isFavorite, NULL FROM media WHERE \(inTimeRange)",
                    arguments: range,
                    into: &result)
                return result
            }
        }
        return []
    }
}

// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import PhotosDomain
import PhotosModel

extension LibraryStore {
    // MARK: Search

    /// The conditions of a search. Server memberships (tags, people) are applied to the rows by default; paged queries
    /// can put them into SQL through `json_each` so that a page is filled only with matching rows.
    ///
    /// Within an album all of its photos are searched: albums are the same in "My Photos" and "All Photos".
    func searchConditions(
        _ search: LibrarySearch, membershipsInSQL: Bool = false, includeText: Bool = true
    ) -> (String, StatementArguments) {
        var conditions = [search.albumIds.isEmpty ? visible : Self.visible]
        var arguments: StatementArguments = []
        // Trigram tokens need three characters; shorter words are looked up by scanning the indexed text.
        let terms = search.terms
        if includeText {
            let indexed = terms.filter { $0.unicodeScalars.count >= 3 }
            if !indexed.isEmpty {
                conditions.append("media.fileId IN (SELECT rowid FROM searchIndex WHERE searchIndex MATCH ?)")
                arguments += [SearchIndex.matchExpression(indexed)]
            }
            for term in terms where term.unicodeScalars.count < 3 {
                conditions.append("media.fileId IN (SELECT rowid FROM searchIndex WHERE text LIKE ? ESCAPE '\\')")
                arguments += ["%" + Self.likeEscaped(term) + "%"]
            }
        }
        if !search.places.isEmpty {
            conditions.append("media.place IN (\(search.places.map { _ in "?" }.joined(separator: ",")))")
            for place in search.places { arguments += [place] }
        }
        if !search.dateRanges.isEmpty {
            let ranges = search.dateRanges.map { _ in "(\(Self.timestamp) >= ? AND \(Self.timestamp) < ?)" }
            conditions.append("(" + ranges.joined(separator: " OR ") + ")")
            for range in search.dateRanges {
                arguments += [range.lowerBound.timeIntervalSince1970, range.upperBound.timeIntervalSince1970]
            }
        }
        if search.favoritesOnly { conditions.append("media.isFavorite = 1") }
        if search.videosOnly { conditions.append("media.kind = 'video'") }
        if search.photosOnly { conditions.append("media.kind = 'image'") }
        if let stars = search.minimumRating, case let (condition, values)? = CullingStore.condition(for: .rating(atLeast: stars)) {
            conditions.append(condition)
            arguments += values
        }
        if !search.albumIds.isEmpty {
            let marks = search.albumIds.map { _ in "?" }.joined(separator: ",")
            conditions.append("media.fileId IN (SELECT fileId FROM albumItem WHERE albumId IN (\(marks)))")
            for id in search.albumIds { arguments += [id] }
        }
        // The camera data read for Insights (`photoExif`), the one copy of it in the index (SPEC §22.3).
        for (column, names) in [("camera", search.cameras), ("lens", search.lenses)] where !names.isEmpty {
            let marks = names.map { _ in "?" }.joined(separator: ",")
            conditions.append("media.fileId IN (SELECT fileId FROM photoExif WHERE \(column) IN (\(marks)))")
            for name in names { arguments += [name] }
        }
        if membershipsInSQL {
            for set in search.memberships {
                guard !set.isEmpty else {
                    conditions.append("0")
                    continue
                }
                conditions.append("media.fileId IN (SELECT value FROM json_each(?))")
                arguments += [Self.jsonArray(set)]
            }
        }
        return (conditions.joined(separator: " AND "), arguments)
    }

    static func jsonArray(_ ids: Set<FileID>) -> String {
        var result = "["
        result.reserveCapacity(ids.count * 8 + 2)
        var first = true
        for id in ids {
            if !first { result.append(",") }
            first = false
            result += String(id)
        }
        result.append("]")
        return result
    }

    /// SQL for a search. With `after` and `limit` it is one page in display order (the cursor is the last row of the
    /// previous page); with `membershipsInSQL` server memberships are part of the query so a page is never short.
    func searchSQL(
        _ search: LibrarySearch, columns: String, after cursor: LibrarySearchCursor? = nil, limit: Int? = nil,
        membershipsInSQL: Bool = false
    ) -> (String, StatementArguments) {
        var (whereClause, arguments) = searchConditions(search, membershipsInSQL: membershipsInSQL)
        if let cursor {
            whereClause += " AND (\(Self.timestamp) < ? OR (\(Self.timestamp) = ? AND media.fileId < ?))"
            arguments += [cursor.timestamp, cursor.timestamp, cursor.fileId]
        }
        var sql = "SELECT \(columns) FROM media WHERE \(whereClause) \(Self.displayOrder)"
        if let limit { sql += " LIMIT \(max(0, limit))" }
        return (sql, arguments)
    }

    /// One page of search results as lightweight rows, newest first, with a stable cursor for the next page. All
    /// matches remain reachable; no full result array is materialized.
    public func searchPage(_ search: LibrarySearch, after cursor: LibrarySearchCursor? = nil, limit: Int = 200) async throws
        -> LibrarySearchPage
    {
        let limit = max(1, limit)
        return try await database.writer.read { db in
            let extrasAll = try albumOnlyMatches(search, db: db).map(GridMedia.init)
            let extras =
                cursor.map { cursor in
                    extrasAll.filter {
                        let timestamp = $0.timestamp.timeIntervalSince1970
                        return timestamp < cursor.timestamp || (timestamp == cursor.timestamp && $0.fileId < cursor.fileId)
                    }
                } ?? extrasAll
            let sortedExtras = Self.newestFirst(extras, timestamp: \.timestamp, fileId: \.fileId)
            // Enough indexed rows for the page even when every collection-only match comes before them.
            let fetchLimit = limit + sortedExtras.count + 1
            // Broad text searches (a word present in many rows) are answered from the newest rows first: scanning only a
            // bounded prefix of the timeline index avoids materializing the whole FTS match set for the first page.
            if let fast = try searchPageFromNewestPrefix(
                search, db: db, after: cursor, limit: limit, fetchLimit: fetchLimit, extras: sortedExtras)
            {
                return fast
            }
            let (sql, arguments) = searchSQL(
                search, columns: Self.gridColumns, after: cursor, limit: fetchLimit, membershipsInSQL: true)
            var indexed: [GridMedia] = []
            indexed.reserveCapacity(min(fetchLimit, 1024))
            let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
            while let row = try rows.next() { indexed.append(GridMedia(gridRow: row)) }
            let merged = sortedExtras.isEmpty ? indexed : Self.newestFirst(indexed + sortedExtras, timestamp: \.timestamp, fileId: \.fileId)
            let page = Array(merged.prefix(limit))
            let next =
                merged.count > limit
                ? page.last.map { LibrarySearchCursor(timestamp: $0.timestamp.timeIntervalSince1970, fileId: $0.fileId) } : nil
            return LibrarySearchPage(rows: page.map(TimelineRow.init), nextCursor: next)
        }
    }

    /// Number of timeline rows inspected before a broad text search falls back to the full FTS query.
    static let searchPrefixScanLimit = 5_000

    /// Opportunistic first-page path for text searches: walks the newest matching rows (other filters in SQL) and checks
    /// the terms against the same indexed text the FTS index holds. Returns nil when the prefix did not contain enough
    /// matches, in which case the full FTS query decides. This keeps broad searches fast without an unbounded FTS
    /// materialization and never truncates a narrow result set.
    func searchPageFromNewestPrefix(
        _ search: LibrarySearch, db: Database, after cursor: LibrarySearchCursor?, limit: Int, fetchLimit: Int,
        extras: [GridMedia]
    ) throws -> LibrarySearchPage? {
        let terms = search.terms
        // Short terms use the FTS table's LIKE fallback, which has different folding; leave them to the full query.
        guard !terms.isEmpty, terms.allSatisfy({ $0.unicodeScalars.count >= 3 }) else { return nil }
        let (baseWhere, baseArguments) = searchConditions(search, membershipsInSQL: true, includeText: false)
        var whereClause = baseWhere
        var arguments = baseArguments
        if let cursor {
            whereClause += " AND (\(Self.timestamp) < ? OR (\(Self.timestamp) = ? AND media.fileId < ?))"
            arguments += [cursor.timestamp, cursor.timestamp, cursor.fileId]
        }
        let scanLimit = Self.searchPrefixScanLimit
        // Join the FTS row for its maintained text (name, place, caption, folder, labels, album titles, tags, people).
        let sql = """
            SELECT media.fileId, searchIndex.text AS searchText FROM media
            JOIN searchIndex ON searchIndex.rowid = media.fileId
            WHERE \(whereClause) \(Self.displayOrder) LIMIT \(scanLimit)
            """
        var matchedIDs: [FileID] = []
        matchedIDs.reserveCapacity(fetchLimit)
        var scanned = 0
        let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
        while let row = try rows.next() {
            scanned += 1
            let fileId: FileID = row[0]
            guard let text: String = row[1] else { continue }
            if terms.allSatisfy({ text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) {
                matchedIDs.append(fileId)
                if matchedIDs.count >= fetchLimit { break }
            }
        }
        let definitive = matchedIDs.count >= fetchLimit || scanned < scanLimit
        guard definitive else { return nil }
        var indexed: [GridMedia] = []
        if !matchedIDs.isEmpty {
            let marks = matchedIDs.map { _ in "?" }.joined(separator: ",")
            let details = try Row.fetchAll(
                db, sql: "SELECT \(Self.gridColumns) FROM media WHERE media.fileId IN (\(marks))", arguments: StatementArguments(matchedIDs)
            )
            var byID: [FileID: GridMedia] = [:]
            for row in details { let item = GridMedia(gridRow: row); byID[item.fileId] = item }
            indexed = matchedIDs.compactMap { byID[$0] }
        }
        let merged = extras.isEmpty ? indexed : Self.newestFirst(indexed + extras, timestamp: \.timestamp, fileId: \.fileId)
        let page = Array(merged.prefix(limit))
        let next =
            merged.count > limit
            ? page.last.map { LibrarySearchCursor(timestamp: $0.timestamp.timeIntervalSince1970, fileId: $0.fileId) } : nil
        return LibrarySearchPage(rows: page.map(TimelineRow.init), nextCursor: next)
    }

    /// The number of matches of a search (index plus collection-only album items).
    public func searchCount(_ search: LibrarySearch) async throws -> Int {
        try await database.writer.read { db in
            let (whereClause, arguments) = searchConditions(search, membershipsInSQL: true)
            let indexed = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM media WHERE \(whereClause)", arguments: arguments) ?? 0
            let extra = try albumOnlyMatches(search, db: db).count
            return indexed + extra
        }
    }

    /// Details of search results, including photos known only from albums (not in the timeline index).
    public func gridMediaForSearch(_ fileIds: [FileID]) async throws -> [FileID: GridMedia] {
        try await database.writer.read { db in
            var result = try Self.gridMedia(db, fileIds)
            let missing = fileIds.filter { result[$0] == nil }
            if !missing.isEmpty {
                for record in try CollectionMediaRecord.fetchAll(db, keys: missing) { result[record.fileId] = GridMedia(record.item) }
            }
            return result
        }
    }

    /// Search results as grid rows, newest first.
    public func search(_ search: LibrarySearch) async throws -> [GridMedia] {
        let (sql, arguments) = searchSQL(search, columns: Self.gridColumns)
        return try await database.writer.read { db in
            var result: [GridMedia] = []
            let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
            while let row = try rows.next() {
                let fileId: FileID = row[0]
                if search.memberships.allSatisfy({ $0.contains(fileId) }) { result.append(GridMedia(gridRow: row)) }
            }
            let extra = try albumOnlyMatches(search, db: db)
            guard !extra.isEmpty else { return result }
            return Self.newestFirst(result + extra.map(GridMedia.init), timestamp: \.timestamp, fileId: \.fileId)
        }
    }

    /// Search results as full items (smart albums), newest first.
    public func searchItems(_ search: LibrarySearch) async throws -> [MediaItem] {
        let (sql, arguments) = searchSQL(search, columns: "media.*")
        return try await database.writer.read { db in
            let items = try MediaItem.fetchAll(db, sql: sql, arguments: arguments)
            let found = items.filter { item in search.memberships.allSatisfy { $0.contains(item.fileId) } }
            let extra = try albumOnlyMatches(search, db: db)
            guard !extra.isEmpty else { return found }
            return Self.newestFirst(found + extra, timestamp: \.timestamp, fileId: \.fileId)
        }
    }

    static func newestFirst<T>(_ items: [T], timestamp: (T) -> Date, fileId: (T) -> FileID) -> [T] {
        items.sorted { a, b in
            let (ta, tb) = (timestamp(a), timestamp(b))
            return ta != tb ? ta > tb : fileId(a) > fileId(b)
        }
    }

    /// Photos of albums that are not in the timeline index (other people's photos in albums shared with the user, own
    /// albums' photos outside the timeline folders), matched by the album filters and by free text over their name,
    /// place, caption and album titles (SPEC SR-3). Only for searches by text or album: the other criteria alone search
    /// the library. They are known once the album's content was read (`collectionMedia`), and are checked here in Swift
    /// with the same rules as the index (every word a substring, case and diacritics ignored).
    ///
    /// They are not part of "My Photos": there only a search within an album finds them.
    func albumOnlyMatches(_ search: LibrarySearch, db: Database) throws -> [MediaItem] {
        let terms = search.terms
        guard (!terms.isEmpty && scope.scope == .all) || !search.albumIds.isEmpty else { return [] }
        // No collection-only media at all: the join over every album item cannot add a result.
        guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM collectionMedia LIMIT 1)") == true else { return [] }
        var conditions = ["album.kind IN ('own', 'shared')", "albumItem.fileId NOT IN (SELECT fileId FROM media)"]
        var arguments: StatementArguments = []
        if !search.albumIds.isEmpty {
            let marks = search.albumIds.map { _ in "?" }.joined(separator: ",")
            conditions.append("albumItem.fileId IN (SELECT fileId FROM albumItem WHERE albumId IN (\(marks)))")
            for id in search.albumIds { arguments += [id] }
        }
        let sql = """
            SELECT albumItem.fileId, group_concat(album.title, ' ') FROM albumItem JOIN album ON album.id = albumItem.albumId
            WHERE \(conditions.joined(separator: " AND ")) GROUP BY albumItem.fileId
            """
        var titles: [FileID: String] = [:]
        for row in try Row.fetchAll(db, sql: sql, arguments: arguments) { titles[row[0]] = row[1] ?? "" }
        guard !titles.isEmpty else { return [] }
        var result: [MediaItem] = []
        for chunk in Array(titles.keys).chunked(500) {
            for record in try CollectionMediaRecord.fetchAll(db, keys: Array(chunk)) {
                let item = record.item
                guard Self.matches(item, albumTitles: titles[item.fileId] ?? "", search: search, terms: terms) else { continue }
                result.append(item)
            }
        }
        return result
    }

    /// Whether a photo that is not in the index meets a search: what `searchSQL` asks of an indexed one.
    static func matches(_ item: MediaItem, albumTitles: String, search: LibrarySearch, terms: [String]) -> Bool {
        guard !item.isLivePhotoVideo, !item.isArchived else { return false }
        if !terms.isEmpty {
            let fields = [item.name, item.place, item.placeCountry, item.caption, albumTitles].compactMap { $0 }
            let text = fields.joined(separator: " ")
            for term in terms where text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) == nil { return false }
        }
        if !search.places.isEmpty && !search.places.contains(item.place ?? "") { return false }
        if !search.dateRanges.isEmpty && !search.dateRanges.contains(where: { $0.contains(item.timestamp) }) { return false }
        if search.favoritesOnly && !item.isFavorite { return false }
        if search.videosOnly && item.kind != .video { return false }
        if search.photosOnly && item.kind != .image { return false }
        // Ratings are tags of the user's own files and camera data is read for the library's photos; photos only known
        // from albums have neither here.
        if search.minimumRating != nil || !search.cameras.isEmpty || !search.lenses.isEmpty { return false }
        return search.memberships.allSatisfy { $0.contains(item.fileId) }
    }

    /// The places most visible items were taken at, the ones with more photos first (the search start screen).
    public func mostPhotographedPlaces(limit: Int) async throws -> [String] {
        try await database.writer.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT media.place FROM media WHERE media.place IS NOT NULL AND media.place <> '' AND \(visible)
                    GROUP BY media.place ORDER BY count(*) DESC, media.place LIMIT ?
                    """, arguments: [limit])
        }
    }

    /// The names of the places visible items were taken at, sorted (search suggestions).
    public func placeNames() async throws -> [String] {
        try await database.writer.read { db in
            try String.fetchAll(
                db,
                sql:
                    "SELECT DISTINCT media.place FROM media WHERE media.place IS NOT NULL AND media.place <> '' AND \(visible) ORDER BY 1"
            )
        }
    }
}

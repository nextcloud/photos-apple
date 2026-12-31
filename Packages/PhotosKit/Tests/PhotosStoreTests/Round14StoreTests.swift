// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Testing

@testable import PhotosDomain
@testable import PhotosModel
@testable import PhotosStore

@Suite struct Round14StoreTests {
    let base = Date(timeIntervalSince1970: 1_700_000_000)

    func item(_ id: FileID, offset: TimeInterval, favorite: Bool = false, caption: String? = nil, place: String? = nil) -> MediaItem {
        let date = base.addingTimeInterval(-offset)
        return MediaItem(
            fileId: id, path: "/Photos/IMG_\(id).jpg", mimeType: "image/jpeg", etag: "e\(id)", modifiedAt: date, capturedAt: date,
            place: place, isFavorite: favorite, caption: caption)
    }

    @Test func searchPagesTraverseEveryMatchInOrder() async throws {
        let database = try AccountDatabase.temporary()
        defer { SyntheticLibrary.remove(database) }
        let library = LibraryStore(database: database)
        let seeded: [MediaItem] = (1...25).map { index in
            let id = FileID(index)
            let favorite = index % 4 == 0
            let caption: String? = index % 3 == 0 ? "beach sunset" : nil
            let place: String? = index % 5 == 0 ? "Berlin" : nil
            return item(id, offset: Double(index) * 3600, favorite: favorite, caption: caption, place: place)
        }
        try library.upsert(seeded)
        // A photo known only from an album (not in the timeline index), matched by its caption.
        let shared = MediaItem(
            fileId: 900, path: "/Shared/album/beach.jpg", mimeType: "image/jpeg", etag: "s900",
            modifiedAt: base, capturedAt: base, caption: "beach in the album")
        try await database.writer.write { db in
            try CollectionMediaRecord(fileId: 900, item: shared).insert(db)
            try db.execute(
                sql: "INSERT INTO album(id, kind, name, title) VALUES ('own:a', 'own', 'a', 'A')")
            try db.execute(
                sql: "INSERT INTO albumItem(albumId, fileId, childName, position) VALUES ('own:a', 900, 'beach.jpg', 0)")
        }

        let search = LibrarySearch(texts: ["beach"])
        let allResults = try await library.search(search)
        let all: [FileID] = allResults.map { $0.fileId }
        #expect(all.contains(900))
        #expect(try await library.searchCount(search) == all.count)

        var collected: [FileID] = []
        var cursor: LibrarySearchCursor?
        var pages = 0
        repeat {
            let page = try await library.searchPage(search, after: cursor, limit: 4)
            #expect(page.rows.count <= 4)
            collected += page.rows.map(\.fileId)
            cursor = page.nextCursor
            pages += 1
        } while cursor != nil
        #expect(pages > 1)
        #expect(collected == all)
        #expect(Set(collected).count == collected.count)

        // Server memberships are part of the paged SQL, so every page is full of matching rows and no result is skipped.
        var allowed = Set<FileID>((1...25).filter { $0 % 2 == 0 }.map(FileID.init))
        allowed.insert(900)
        let membershipSearch = LibrarySearch(texts: ["beach"], memberships: [allowed])
        let expectedResults = try await library.search(membershipSearch)
        let expected: [FileID] = expectedResults.map { $0.fileId }
        var filtered: [FileID] = []
        var membershipCursor: LibrarySearchCursor?
        repeat {
            let page = try await library.searchPage(membershipSearch, after: membershipCursor, limit: 3)
            filtered += page.rows.map { $0.fileId }
            membershipCursor = page.nextCursor
        } while membershipCursor != nil
        #expect(filtered == expected)
        #expect(try await library.searchCount(membershipSearch) == expected.count)

        // Details of collection-only results are loaded too.
        let details = try await library.gridMediaForSearch([900])
        #expect(details[900]?.name == "beach.jpg")
    }

    /// The newest-prefix search path and the full FTS query return the same rows for Unicode, multi-word and filtered
    /// searches (including terms shorter than three characters, which use the LIKE fallback).
    @Test func pagedSearchFastPathMatchesFullSearch() async throws {
        let database = try AccountDatabase.temporary()
        defer { SyntheticLibrary.remove(database) }
        let library = LibraryStore(database: database)
        let captions = ["München im Sommer", "Zürich am See", "Straße nach Hause", "東京の夜", "Berlin sunset", "Alpenwanderung"]
        let seeded: [MediaItem] = (1...24).map { index in
            let id = FileID(index)
            let caption = captions[index % captions.count]
            let place = index % 3 == 0 ? "München" : (index % 3 == 1 ? "Berlin" : nil)
            return item(id, offset: Double(index) * 3600, favorite: index % 4 == 0, caption: caption, place: place)
        }
        try library.upsert(seeded)
        let queries = [
            LibrarySearch(texts: ["munchen"]), LibrarySearch(texts: ["zurich"]), LibrarySearch(texts: ["straße"]),
            LibrarySearch(texts: ["東京"]), LibrarySearch(texts: ["munchen", "sommer"]),
            LibrarySearch(texts: ["berlin"], favoritesOnly: true), LibrarySearch(texts: ["be"]),
        ]
        for search in queries {
            let full = try await library.search(search).map(\.fileId)
            var paged: [FileID] = []
            var cursor: LibrarySearchCursor?
            repeat {
                let page = try await library.searchPage(search, after: cursor, limit: 5)
                paged += page.rows.map(\.fileId)
                cursor = page.nextCursor
            } while cursor != nil
            #expect(paged == full, "paged search differs from the full search")
        }
    }

    @Test func selectionSummaryPredicateMatchesIds() async throws {
        let database = try AccountDatabase.temporary()
        defer { SyntheticLibrary.remove(database) }
        let library = LibraryStore(database: database)
        try library.upsert((1...40).map { item(FileID($0), offset: Double($0) * 3600, favorite: $0 % 3 == 0) })
        let ids = (1...40).filter { $0 % 2 == 0 }.map(FileID.init)
        let byIds = try await library.selectionSummary(ids)
        let matching = LibraryStore(database: database)
        let byFilter = try await matching.selectionSummary(matching: .fileIds(ids))
        #expect(byFilter == byIds)
        let all = try await matching.selectionSummary()
        #expect(all.count == 40)
        #expect(all.favorites == (1...40).filter { $0 % 3 == 0 }.count)
    }

    @Test func incrementalModelPatchKeepsUnrelatedRowsAndSections() throws {
        let rows = (1...120).map { index in
            TimelineRow(
                fileId: FileID(index), timestamp: base.addingTimeInterval(-Double(index) * 86_400), isFavorite: index % 10 == 0)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let model = GridModel(rows: rows, sectioning: .timeline(.day))
        let fullSections = model.sections

        // Favourite toggle: in place, only the changed row and its tile are touched.
        var favourite = rows[10]
        favourite.isFavorite.toggle()
        let content = try #require(model.applyingPatch(upserted: [favourite], removed: []))
        #expect(content.change == .content([favourite.fileId]))
        #expect(content.model.sections == fullSections)
        #expect(content.model.count == model.count)
        #expect(content.model.row(id: favourite.fileId)?.isFavorite == favourite.isFavorite)
        #expect(model.row(id: favourite.fileId)?.isFavorite != favourite.isFavorite, "the old model is unchanged")

        // Insertion: a new day at the newest end; the resulting model equals a full rebuild.
        let inserted = TimelineRow(fileId: 500, timestamp: base.addingTimeInterval(3600))
        let withInsert = [inserted] + rows
        let insertedPatch = try #require(model.applyingPatch(upserted: [inserted], removed: []))
        let insertedFull = GridModel(rows: withInsert, sectioning: .timeline(.day))
        #expect(insertedPatch.model.ids == insertedFull.ids)
        #expect(insertedPatch.model.sections == insertedFull.sections)
        #expect(insertedPatch.change != .none && insertedPatch.change != .structure)

        // Removal: an existing row disappears; unrelated sections stay.
        let removed = rows[2].fileId
        let removal = try #require(model.applyingPatch(upserted: [], removed: [removed]))
        let removalFull = GridModel(rows: rows.filter { $0.fileId != removed }, sectioning: .timeline(.day))
        #expect(removal.model.ids == removalFull.ids)
        #expect(removal.model.sections == removalFull.sections)
        #expect(removal.model.row(id: removed) == nil)

        // Date change: moved to the oldest end, matching the full rebuild.
        var moved = rows[119]
        moved.timestamp = base.addingTimeInterval(-200 * 86_400)
        let movedPatch = try #require(model.applyingPatch(upserted: [moved], removed: []))
        let movedFull = GridModel(
            rows: rows.map { $0.fileId == moved.fileId ? moved : $0 }, sectioning: .timeline(.day))
        #expect(movedPatch.model.ids == movedFull.ids)
        #expect(movedPatch.model.sections == movedFull.sections)
    }

    @Test(.timeLimit(.minutes(1))) func largeFavoriteBatchStaysIncremental() async throws {
        let database = try AccountDatabase.temporary()
        defer { SyntheticLibrary.remove(database) }
        let library = LibraryStore(database: database)
        let count = 10_000
        try library.upsert((1...count).map { item(FileID($0), offset: Double($0) * 60) })
        var iterator = library.observeTimelineUpdates(coalescing: .milliseconds(30)).makeAsyncIterator()
        guard case .replace(let initial) = try await iterator.next() else {
            Issue.record("the first observation must be a full result")
            return
        }
        #expect(initial.count == count)
        try await database.writer.write { db in try db.execute(sql: "UPDATE media SET isFavorite = 1") }
        let next = try await iterator.next()
        guard case .patch(let changed, let removed) = next else {
            Issue.record("10 000 favourite changes must stay an incremental patch")
            return
        }
        #expect(changed.count == count)
        #expect(changed.allSatisfy { $0.isFavorite })
        #expect(removed.isEmpty)
    }

    @Test func timelineObservationEmitsPatchForFavorite() async throws {
        let database = try AccountDatabase.temporary()
        defer { SyntheticLibrary.remove(database) }
        let library = LibraryStore(database: database)
        try library.upsert((1...8).map { item(FileID($0), offset: Double($0) * 3600) })
        var iterator = library.observeTimelineUpdates(coalescing: .milliseconds(30)).makeAsyncIterator()
        let first = try await iterator.next()
        guard case .replace(let initial) = first else {
            Issue.record("the first observation must be a full result")
            return
        }
        #expect(initial.count == 8)
        let updated = item(3, offset: 3 * 3600, favorite: true)
        try library.upsert([updated])
        let next = try await iterator.next()
        guard case .patch(let changed, let removed) = next else {
            Issue.record("a single favourite must arrive as a patch")
            return
        }
        #expect(changed.map(\.fileId) == [3])
        #expect(changed.first?.isFavorite == true)
        #expect(removed.isEmpty)
    }
}

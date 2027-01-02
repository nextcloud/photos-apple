// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Testing

@testable import PhotosAppUI
@testable import PhotosDomain
@testable import PhotosModel
@testable import PhotosStore

/// The production Library feed: lightweight timeline rows, bounded tile details and paged search.
@MainActor
@Suite struct Round14GridFeedTests {
    let base = Date(timeIntervalSince1970: 1_700_000_000)

    func item(_ id: FileID, offset: TimeInterval, caption: String? = nil) -> MediaItem {
        let date = base.addingTimeInterval(-offset)
        return MediaItem(
            fileId: id, path: "/Photos/IMG_\(id).jpg", mimeType: "image/jpeg", etag: "e\(id)", modifiedAt: date, capturedAt: date,
            caption: caption)
    }

    func remove(_ database: AccountDatabase) {
        try? database.writer.close()
        let path = database.url.path(percentEncoded: false)
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }

    func wait(until condition: @MainActor () -> Bool, timeout: Duration = .seconds(30)) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition(), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func theLibraryFeedUsesLightweightRowsAndLoadsBoundedDetails() async throws {
        let database = try AccountDatabase.temporary()
        defer { remove(database) }
        let library = LibraryStore(database: database)
        try library.upsert((1...30).map { item(FileID($0), offset: Double($0) * 3600) })
        let feed = GridFeed()
        feed.observeTimeline(library, filter: .all, excludedFolders: [], stacksCopies: false)
        await wait { feed.loaded && feed.count == 30 }
        #expect(feed.model.isLightweight)
        #expect(feed.items.isEmpty, "the lightweight timeline must not materialize GridMedia for the library")
        #expect(feed.model.row(id: 7)?.fileId == 7)

        // Details of visible tiles are read in a batch, not with the model.
        feed.requestDetails(for: [7, 8, 9])
        await wait { feed.detail(for: 7) != nil && feed.detail(for: 8) != nil && feed.detail(for: 9) != nil }
        #expect(feed.detail(for: 7)?.name == "IMG_7.jpg")
        #expect(feed.detail(for: 1000) == nil)
        #expect(feed.detail(for: 7) != nil)

        // The detail cache is bounded independently of the library size.
        feed.trimDetailCache(to: 1)
        #expect(feed.detail(for: 7) == nil || feed.detail(for: 8) == nil || feed.detail(for: 9) == nil)
        feed.handleMemoryPressure()
        feed.cancel()
    }

    @Test func timelineSectionsSurviveInitialLoadAndZoomChanges() async throws {
        let database = try AccountDatabase.temporary()
        defer { remove(database) }
        let library = LibraryStore(database: database)
        let calendar = Calendar.current
        let noon = try #require(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: base))
        let items = try (1...45).map { index in
            let date = try #require(calendar.date(byAdding: .day, value: -index, to: noon))
            return item(FileID(index), offset: base.timeIntervalSince(date))
        }
        try library.upsert(items)
        let feed = GridFeed()
        defer { feed.cancel() }
        feed.observeTimeline(library, filter: .all, excludedFolders: [], stacksCopies: false)
        await wait { feed.loaded && feed.count == 45 }

        #expect(feed.model.sectioning == .timeline(.day))
        #expect(feed.model.sections.count == 45)
        #expect(feed.model.sections.allSatisfy { $0.kind == .day })
        let ids = feed.model.ids
        feed.requestDetails(for: [7, 8])
        await wait { feed.detail(for: 7) != nil && feed.detail(for: 8) != nil }
        let detailsRevision = feed.detailsRevision
        feed.setGranularity(.month)
        #expect(feed.model.sectioning == .timeline(.month))
        #expect(feed.model.sections.count < 45)
        #expect(feed.model.ids == ids)
        #expect(feed.detail(for: 7) != nil && feed.detail(for: 8) != nil, "zoom must not evict loaded photo details")
        feed.setGranularity(.day)
        #expect(feed.model.sections.count == 45)
        #expect(feed.model.ids == ids)
        #expect(feed.detailsRevision == detailsRevision, "layout-only changes must not refetch tile metadata")
    }

    @Test func trimmingDetailsKeepsRecentlyUsedTiles() async throws {
        let database = try AccountDatabase.temporary()
        defer { remove(database) }
        let library = LibraryStore(database: database)
        try library.upsert((1...10).map { item(FileID($0), offset: Double($0)) })
        let feed = GridFeed()
        defer { feed.cancel() }
        feed.observeTimeline(library, filter: .all, excludedFolders: [], stacksCopies: false)
        await wait { feed.loaded && feed.count == 10 }
        feed.requestDetails(for: Array(1...10).map(FileID.init))
        await wait { (1...10).allSatisfy { feed.detail(for: FileID($0)) != nil } }
        for id: FileID in [8, 3, 5] { #expect(feed.detail(for: id) != nil) }
        feed.trimDetailCache(to: 3)
        for id: FileID in [8, 3, 5] { #expect(feed.detail(for: id) != nil) }
        for id: FileID in [1, 2, 4, 6, 7, 9, 10] { #expect(feed.detail(for: id) == nil) }
        feed.trimDetailCache(to: 0)
        #expect(feed.detail(for: 5) == nil)
    }

    @Test func aSingleTimelineChangeArrivesIncrementally() async throws {
        let database = try AccountDatabase.temporary()
        defer { remove(database) }
        let library = LibraryStore(database: database)
        try library.upsert((1...12).map { item(FileID($0), offset: Double($0) * 3600) })
        let feed = GridFeed()
        feed.observeTimeline(library, filter: .all, excludedFolders: [], stacksCopies: false)
        await wait { feed.loaded && feed.count == 12 }
        let sections = feed.model.sections
        let revision = feed.update.revision
        try library.upsert([item(4, offset: 4 * 3600).withFavorite(true)])
        await wait { feed.update.revision > revision }
        #expect(feed.model.sections == sections, "a favourite change must not rebuild the timeline")
        #expect(feed.model.row(id: 4)?.isFavorite == true)
        feed.cancel()
    }

    /// A stack plan is refreshed for new or removed rows, so a new copy joins its stack instead of appearing as a
    /// duplicate tile, and the leader's member list stays current.
    @Test func aNewCopyUpdatesItsStackIncrementally() async throws {
        let database = try AccountDatabase.temporary()
        defer { remove(database) }
        let library = LibraryStore(database: database)
        var jpg = item(1, offset: 100)
        jpg.path = "/Photos/IMG_5.jpg"
        jpg.name = "IMG_5.jpg"
        var heic = item(2, offset: 100)
        heic.path = "/Photos/IMG_5.HEIC"
        heic.name = "IMG_5.HEIC"
        heic.mimeType = "image/heic"
        let others = (10...21).map { item(FileID($0), offset: Double($0) * 3600) }
        try library.upsert([jpg, heic] + others)
        let feed = GridFeed()
        feed.observeTimeline(library, filter: .all, excludedFolders: [], stacksCopies: true)
        await wait { feed.loaded && feed.count == 13 }
        #expect(feed.model.row(id: 1)?.stack == [1, 2])
        #expect(feed.model.row(id: 2) == nil, "the HEIC copy is behind the JPEG tile")
        let revision = feed.update.revision
        var png = item(500, offset: 100)
        png.path = "/Photos/IMG_5.png"
        png.name = "IMG_5.png"
        png.mimeType = "image/png"
        try library.upsert([png])
        await wait { feed.update.revision > revision && feed.model.row(id: 1)?.stack.contains(500) == true }
        #expect(feed.model.count == 13, "a new copy must not add a second tile for the shot")
        #expect(Set(feed.model.row(id: 1)?.stack ?? []) == Set([1, 2, 500]))
        #expect(feed.model.row(id: 1)?.stack.first == 1, "the JPEG stays the stack's leader tile")
        #expect(feed.model.row(id: 500) == nil)
        feed.cancel()
    }

    @Test func searchPagesLoadProgressivelyAndReachEveryResult() async throws {
        let database = try AccountDatabase.temporary()
        defer { remove(database) }
        let library = LibraryStore(database: database)
        try library.upsert((1...15).map { item(FileID($0), offset: Double($0) * 3600, caption: "beach") })
        let feed = GridFeed()
        let search = LibrarySearch(texts: ["beach"])
        try await feed.beginSearch(library: library, search: search, pageSize: 4)
        #expect(feed.model.isLightweight)
        #expect(feed.count == 4)
        #expect(feed.hasMoreSearchResults)
        #expect(feed.model.ids == [4, 3, 2, 1], "results are in display order, oldest first")
        feed.requestDetails(for: [2, 3])
        await wait { feed.detail(for: 2) != nil && feed.detail(for: 3) != nil }
        #expect(feed.detail(for: 2)?.name == "IMG_2.jpg")

        for _ in 0..<10 where feed.hasMoreSearchResults {
            feed.loadMore()
            await wait { !feed.isLoadingMore && (feed.count > 4 || !feed.hasMoreSearchResults) }
            // A page may be loading asynchronously; wait for either progress or the end.
            if feed.isLoadingMore { continue }
        }
        await wait { !feed.hasMoreSearchResults && !feed.isLoadingMore }
        #expect(feed.count == 15)
        #expect(Set(feed.model.ids) == Set((1...15).map(FileID.init)))
        feed.cancel()
    }
}

extension MediaItem {
    func withFavorite(_ value: Bool) -> MediaItem {
        var copy = self
        copy.isFavorite = value
        return copy
    }
}

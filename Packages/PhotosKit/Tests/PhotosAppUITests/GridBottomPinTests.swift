// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import PhotosDomain
import PhotosModel
import PhotosStore
import Testing

@testable import PhotosAppUI

/// Whether a grid stays at its newest photos (`GridBottomPin`), and which bottom bar that means (SPEC §17.5).
@Suite struct GridBottomPinTests {
    func layout(_ height: Double, bottomInset: Double = 80, viewport: Double = 800) -> GridBottomPin.Layout {
        GridBottomPin.Layout(contentHeight: height, topInset: 100, bottomInset: bottomInset, viewportHeight: viewport)
    }

    @Test func aGridWithoutASizeStaysPinned() {
        var pin = GridBottomPin()
        // The first layout passes come before the grid has a height, then with the offset still at the top.
        let moves1 = pin.update(offset: 0, layout: layout(0, viewport: 0))
        #expect(!moves1)
        let moves2 = pin.update(offset: -100, layout: layout(5000, viewport: 0))
        #expect(!moves2)
        #expect(pin.isPinned && pin.isNear)
        let moves3 = pin.update(offset: -100, layout: layout(5000))
        #expect(moves3, "Has to be put at the bottom")
        #expect(pin.isPinned && pin.isNear, "The bar must not hear that the grid is away from the newest photos")
    }

    @Test func photosAndBarsThatComeMoveThePinnedGridAlong() {
        var pin = GridBottomPin()
        let first = layout(5000)
        _ = pin.update(offset: first.bottomOffset, layout: first)
        let moves4 = pin.update(offset: first.bottomOffset, layout: layout(9000))
        #expect(moves4)
        let grown = layout(9000)
        let moves5 = pin.update(offset: grown.bottomOffset, layout: grown)
        #expect(!moves5)
        let moves6 = pin.update(offset: grown.bottomOffset, layout: layout(9000, bottomInset: 140))
        #expect(moves6)
        #expect(pin.isPinned && pin.isNear)
    }

    /// Turning the iPhone: UIKit put the old offset back in the middle of its own layout, which counted as a scroll away
    /// from the newest photos, and the grid stayed months before them.
    @Test func anOffsetThatDidNotLastIsNoScroll() {
        var pin = GridBottomPin()
        let portrait = layout(5000)
        let landscape = layout(6000, bottomInset: 60)
        _ = pin.update(offset: portrait.bottomOffset, layout: portrait)
        let moves1 = pin.update(offset: portrait.bottomOffset, layout: landscape)
        #expect(moves1)
        let moves2 = pin.update(offset: portrait.bottomOffset, layout: landscape)
        #expect(moves2, "Sent to the bottom again")
        #expect(pin.isPinned && pin.isNear)
        let moves3 = pin.update(offset: landscape.bottomOffset, layout: landscape)
        #expect(!moves3)
        // Arrived: from now on a movement is one.
        _ = pin.update(offset: landscape.bottomOffset - 200, layout: landscape)
        #expect(!pin.isPinned && !pin.isNear)
    }

    /// A finger on the grid is never overruled.
    @Test func theUserWinsOverAnOffsetStillOwed() {
        var pin = GridBottomPin()
        _ = pin.update(offset: layout(5000).bottomOffset, layout: layout(5000))
        _ = pin.update(offset: layout(5000).bottomOffset, layout: layout(9000))
        let moves = pin.update(offset: 3000, layout: layout(9000), byUser: true)
        #expect(!moves && !pin.isPinned)
    }

    @Test func aScrollUnpinsAndTheBarHasSlack() {
        var pin = GridBottomPin()
        let layout = layout(5000)
        let bottom = layout.bottomOffset
        _ = pin.update(offset: bottom, layout: layout)
        _ = pin.update(offset: bottom - 60, layout: layout)
        #expect(!pin.isPinned)
        #expect(pin.isNear, "A little scroll keeps the tab bar")
        _ = pin.update(offset: bottom - 101, layout: layout)
        #expect(!pin.isNear)
        // More to leave than to come back.
        _ = pin.update(offset: bottom - 60, layout: layout)
        #expect(!pin.isNear)
        _ = pin.update(offset: bottom - 40, layout: layout)
        #expect(pin.isNear && !pin.isPinned)
        // Past the bottom, in the rubber band, is the bottom.
        _ = pin.update(offset: bottom + 30, layout: layout)
        #expect(pin.isPinned)
    }

    @Test func aScrolledGridIsNotPulledDownByNewPhotos() {
        var pin = GridBottomPin()
        let first = layout(5000)
        _ = pin.update(offset: first.bottomOffset, layout: first)
        _ = pin.update(offset: 1000, layout: first)
        let moves7 = pin.update(offset: 1000, layout: layout(9000))
        #expect(!moves7)
        #expect(!pin.isPinned)
    }

    @Test func contentShorterThanTheScreenIsAtItsNewestPhotos() {
        var pin = GridBottomPin()
        let short = layout(300)
        #expect(short.bottomOffset == -100)
        let moves8 = pin.update(offset: -100, layout: short)
        #expect(!moves8)
        #expect(pin.isPinned && pin.isNear)
    }

    @Test func aGridThatOpensAtItsTopIsNeverPinned() {
        var pin = GridBottomPin()
        pin.open(atBottom: false)
        let moves9 = pin.update(offset: -100, layout: layout(5000))
        #expect(!moves9)
        #expect(!pin.isPinned)
        // Not even when all of it fits: an album that grows stays at its top.
        _ = pin.update(offset: -100, layout: layout(300))
        _ = pin.update(offset: -99, layout: layout(300))
        #expect(!pin.isPinned)
        let moves10 = pin.update(offset: -100, layout: layout(5000))
        #expect(!moves10)
    }

    @Test func theWayToTheNewestPhotosCountsAsArrived() {
        var pin = GridBottomPin()
        let layout = layout(5000)
        _ = pin.update(offset: layout.bottomOffset, layout: layout)
        _ = pin.update(offset: 0, layout: layout)
        #expect(!pin.isNear)
        pin.headToBottom()
        #expect(pin.isNear)
        _ = pin.update(offset: 2000, layout: layout)
        #expect(pin.isNear, "The bar changes once, not again on the way")
        // A finger stops it half way.
        pin.endHeading()
        pin.placed(offset: 2000, layout: layout)
        #expect(!pin.isNear && !pin.isPinned)
    }
}

/// Exactly one bottom bar, always (SPEC §17.5).
@Suite struct LibraryBottomBarTests {
    func wanted(
        isTimeline: Bool = true, isSelecting: Bool = false, hasLevels: Bool = true, level: LibraryZoomLevel? = .all,
        isNearNewest: Bool = false,
        showsActivity: Bool = false
    ) -> LibraryBottomBar {
        LibraryBottomBar.wanted(
            isTimeline: isTimeline, isSelecting: isSelecting, hasLevels: hasLevels, level: level, isNearNewest: isNearNewest,
            showsActivity: showsActivity)
    }

    @Test func theLevelsShowOnlyAwayFromTheNewestPhotos() {
        #expect(wanted() == .levels)
        #expect(wanted(isNearNewest: true) == .tabs)
        #expect(wanted(level: .years, isNearNewest: true) == .levels)
        #expect(wanted(showsActivity: true) == .tabs)
        #expect(wanted(isTimeline: false) == .tabs)
    }

    /// The level is remembered: with it on years and no photos (yet) there was no bottom bar at all.
    @Test func withoutPhotosThereIsTheTabBar() {
        #expect(wanted(hasLevels: false, level: .years) == .tabs)
        #expect(wanted(level: nil) == .tabs)
    }

    /// The tab bar was under the selection's actions when the selection started at the newest photos.
    @Test func selectingHidesBothBars() {
        #expect(wanted(isSelecting: true, hasLevels: false, isNearNewest: true, showsActivity: true) == .selection)
        #expect(wanted(isTimeline: false, isSelecting: true) == .tabs)
        var handover = LibraryBarHandover()
        for settled in [LibraryBottomBar.tabs, .levels, .selection] {
            handover.settle(on: settled)
            #expect(handover.hidesTabs(wanted: .selection) && !handover.showsLevels(wanted: .selection))
        }
        // Done: the tab bar comes back at once.
        #expect(!handover.hidesTabs(wanted: .tabs))
    }

    @Test func theBarsNeverMeet() {
        var handover = LibraryBarHandover()
        for wanted in [LibraryBottomBar.levels, .tabs, .levels] {
            // Between the two there is a moment with neither, never one with both.
            #expect(handover.hidesTabs(wanted: wanted) && !handover.showsLevels(wanted: wanted))
            handover.settle(on: wanted)
            #expect(handover.hidesTabs(wanted: wanted) == (wanted == .levels))
            #expect(handover.showsLevels(wanted: wanted) == (wanted == .levels))
        }
    }

    @Test func thePillNamesTheLevelShown() {
        for level in LibraryZoomLevel.allCases { #expect(LibraryZoomSegments.barLevels(showing: level).contains(level)) }
        #expect(LibraryZoomSegments.barLevels(showing: .all) == [.years, .months, .all])
    }
}

/// Where grids open, and in which order they play (SPEC §6.4, §17.2).
@Suite struct GridOrderTests {
    func item(_ id: FileID, day: Double) -> MediaItem {
        let date = Date(timeIntervalSinceReferenceDate: day * 86400)
        return MediaItem(fileId: id, path: "/Photos/\(id).jpg", mimeType: "image/jpeg", etag: "e", modifiedAt: date, capturedAt: date)
    }

    @Test func theModelSaysHowItsItemsCame() {
        let rows = [item(3, day: 3), item(2, day: 2), item(1, day: 1)].map(GridMedia.init)
        let timeline = GridModel(items: rows, sectioning: .timeline(.day))
        #expect(timeline.order == .newestFirst)
        #expect(timeline.ids == [1, 2, 3])
        #expect(timeline.resectioned(.timeline(.year)).order == .newestFirst)
        let album = GridModel(items: rows, sectioning: .flat, order: .asGiven)
        #expect(album.order == .asGiven)
        #expect(album.ids == [3, 2, 1])
    }

    /// A handed over list is turned round in place: a large library is not in memory twice for it.
    @Test func handedOverItemsAreNotCopied() {
        let rows = (0..<5000).map { GridMedia(item(FileID($0), day: Double(5000 - $0))) }
        let handover = GridItemsHandover(rows.map(\.self))
        func address(_ items: [GridMedia]) -> UnsafeRawPointer? { items.withUnsafeBytesOfStorage() }
        var items = handover.take()
        let before = address(items)
        items.reverse()
        #expect(address(items) == before)
        #expect(handover.take().isEmpty)
    }

    /// A smart album's Sort: its order used to be replaced by the time.
    @Test func itemsKeepTheOrderTheyWereGiven() {
        let oldestFirst = [item(1, day: 1), item(2, day: 2), item(3, day: 3)]
        #expect(ItemsPreparation.rows(oldestFirst, order: .asGiven).map(\.fileId) == [1, 2, 3])
        #expect(ItemsPreparation.rows(oldestFirst, order: .newestFirst).map(\.fileId) == [3, 2, 1])
    }

    @Test func aSlideshowOfTheLibraryGoesBackInTime() throws {
        let grid: [FileID] = [10, 20, 30, 40]
        let whole = try #require(SlideshowRequest.from(title: "", gridIds: grid, selected: [], newestLast: true))
        #expect(whole.ids == [40, 30, 20, 10] && whole.startId == 40)
        let album = try #require(SlideshowRequest.from(title: "", gridIds: grid, selected: [], newestLast: false))
        #expect(album.ids == grid && album.startId == 10)
        let one = try #require(SlideshowRequest.from(title: "", gridIds: grid, selected: [20], newestLast: true))
        #expect(one.ids == grid && one.startId == 20)
        let some = try #require(SlideshowRequest.from(title: "", gridIds: grid, selected: [40, 20], newestLast: true))
        #expect(some.ids == [20, 40])
        #expect(SlideshowRequest.from(title: "", gridIds: [], selected: [], newestLast: true) == nil)
    }
}

extension [GridMedia] {
    fileprivate func withUnsafeBytesOfStorage() -> UnsafeRawPointer? {
        withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) }
    }
}

/// The photo menu (SPEC §17.2): what is used every day at once, the rest under More.
@MainActor @Suite struct GridMenuFoldingTests {
    func action(_ id: String, children: [GridMenuAction] = []) -> GridMenuAction {
        GridMenuAction(id: id, title: id, systemImage: "", handler: { _ in }, children: children)
    }

    @Test func rareActionsAreUnderMore() throws {
        let all = ["open", "info", "folder", "similar", "slideshow", "album", "tags", "favorite", "rotate.left"].map { action($0) }
        let folded = GridMenuAction.folded(all)
        #expect(folded.map(\.id) == ["open", "info", "album", "favorite", "more"])
        let more = try #require(folded.last)
        #expect(more.children.map(\.id) == ["folder", "similar", "slideshow", "tags", "rotate.left"])
        // Nothing is lost for the selection bar, whose button is More already.
        #expect(Set(GridMenuAction.unfolded(folded).map(\.id)) == Set(all.map(\.id)))
        // One rare action needs no submenu.
        #expect(GridMenuAction.folded([action("open"), action("tags")]).map(\.id) == ["open", "tags"])
    }

    @Test func accessibilityActionsReachIntoMore() {
        let folded = GridMenuAction.folded([
            action("open"), action("tags"), action("metadata", children: [action("date"), action("place")]),
        ])
        #expect(GridMenuAction.flattened(folded).map(\.title) == ["open", "tags", "metadata: date", "metadata: place"])
    }
}

/// The viewer's pages (SPEC §7.2).
@MainActor @Suite struct ViewerPagesTests {
    let stacks: [FileID: [FileID]] = [20: [20, 21, 22]]

    @Test func pagesPhotosAndNeighbours() {
        let pages = ViewerPages(ids: [10, 20, 30], stacks: stacks, chosen: [20: 22])
        #expect(pages.ids == [10, 20, 30])
        #expect(pages.files == [10, 22, 30])
        #expect(pages.index(of: 30) == 2 && pages.index(of: 22) == nil && pages.index(of: nil) == nil)
        #expect(pages.page(from: 10, delta: 1) == 20 && pages.page(from: 10, delta: -1) == nil)
        #expect(pages.neighbours(of: 10) == [22] && pages.neighbours(of: 20) == [10, 30])
        // A stack stays while one of its copies does.
        let left = ViewerPages(ids: [10, 20, 30], stacks: stacks, removed: [10, 20], chosen: [:])
        #expect(left.ids == [20, 30] && left.files == [21, 30])
    }

    @Test func pagesAreMadeOnceWhileNothingChanges() {
        let cache = ViewerPagesCache()
        let ids: [FileID] = Array(0..<1000)
        for _ in 0..<60 { _ = cache.pages(ids: ids, stacks: stacks, removed: [], chosen: [:]) }
        #expect(cache.builds == 1)
        #expect(cache.pages(ids: ids, stacks: stacks, removed: [5], chosen: [:]).ids.count == 999)
        #expect(cache.builds == 2)
    }
}

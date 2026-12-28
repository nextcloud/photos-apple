// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import PhotosDomain
import PhotosModel
import PhotosStore
import SwiftUI
import Testing

@testable import PhotosAppUI

/// Moves between the Library's zoom levels (SPEC §15.5).
@MainActor
@Suite struct LibraryZoomModelTests {
    let calendar = Calendar.current
    /// The grid's densest zoom step, and one in the middle, on this platform.
    let densest = GridColumns.options.max() ?? 13
    let middle = GridColumns.options[GridColumns.options.count / 2]

    func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    func media(_ id: FileID, _ date: Date, favorite: Bool = false) -> GridMedia {
        GridMedia(
            MediaItem(
                fileId: id, path: "/Photos/\(id).jpg", mimeType: "image/jpeg", etag: "e\(id)", modifiedAt: date, capturedAt: date,
                isFavorite: favorite))
    }

    func model() throws -> (LibraryZoomModel, UserDefaults) {
        let defaults = try #require(UserDefaults(suiteName: "zoom-\(UUID().uuidString)"))
        let model = LibraryZoomModel(defaults: defaults)
        // Display order, oldest first, as the grid model has the items.
        model.summary = LibrarySummary(
            items: [
                media(5, date(2025, 5, 1)), media(4, date(2025, 5, 1)), media(3, date(2026, 10, 9)), media(2, date(2026, 11, 3)),
                media(1, date(2026, 11, 20), favorite: true),
            ], calendar: calendar)
        return (model, defaults)
    }

    @Test func allPhotosWhileShownGoesToTheNewest() throws {
        let (model, _) = try model()
        var scrolls: [Bool] = []
        model.scrollGridToNewest = { scrolls.append($0) }
        model.select(.all, currentStep: 5)
        #expect(scrolls == [true] && model.level == .all)
        // From the years: the grid, at its newest photos at once.
        model.select(.years, currentStep: 5)
        #expect(scrolls == [true])
        model.showNewest()
        #expect(scrolls == [true, false] && model.level == .all && model.gridPlacement == nil)
    }

    @Test func newestPhotosAskedForBeforeATimelineIsThere() async throws {
        let chrome = LibraryZoomChrome()
        chrome.showNewest()
        let (model, _) = try model()
        var scrolled = false
        model.scrollGridToNewest = { _ in scrolled = true }
        chrome.model = model
        for _ in 0..<100 where !scrolled { await Task.yield() }
        #expect(scrolled)
        // Once.
        scrolled = false
        chrome.model = nil
        chrome.model = model
        for _ in 0..<20 { await Task.yield() }
        #expect(!scrolled)
    }

    @Test func pinchingOutOfTheGridAndBackIn() throws {
        let (model, defaults) = try model()
        var step = 0
        model.setGridStep = { step = $0 }
        #expect(model.level == .all)
        // Out of the densest step on photo 3: its day, and the grid comes back at the default step later.
        model.leaveGrid(from: 3, at: .center, currentStep: densest)
        #expect(model.level == .days)
        #expect(model.focus[.days] == 2026_10_09)
        #expect(defaults.string(forKey: LibraryZoomLevel.storageKey) == "days")
        #expect(model.lastGridStep == GridColumns.default)
        // Out again: the month and the year of that day.
        let day = try #require(model.summary.days.first { $0.id == 2026_10_09 })
        model.move(from: .days, by: -1, bucket: day)
        #expect(model.level == .months)
        #expect(model.focus[.months] == 2026_10)
        let month = try #require(model.summary.months.first { $0.id == 2026_10 })
        model.move(from: .months, by: -1, bucket: month)
        #expect(model.level == .years)
        #expect(model.focus[.years] == 2026)
        // A fast pinch in on 2025 goes through months and days into the grid, at the year's first photo.
        let year = try #require(model.summary.years.first { $0.id == 2025 })
        model.move(from: .years, by: 3, bucket: year, at: UnitPoint(x: 0.5, y: 0.5))
        #expect(model.level == .all)
        #expect(step == GridColumns.default)
        #expect(model.gridPlacement?.fileId == 5, "the year's first photo, in display order")
        // A tapped photo of a day is the one the grid shows.
        model.select(.days, currentStep: middle)
        #expect(model.lastGridStep == middle)
        model.move(from: .days, by: 1, bucket: model.summary.days.last, photo: 5)
        #expect(model.gridPlacement?.fileId == 5)
        #expect(step == middle)
    }

    @Test func pickerAndKeysKeepWhatIsOnScreen() throws {
        let (model, _) = try model()
        model.gridTopItem = { 2 }
        model.select(.months, currentStep: 5)
        #expect(model.level == .months)
        #expect(model.focus[.months] == 2026_11)
        model.visible[.months] = 2025_05
        model.select(.years, currentStep: 5)
        #expect(model.focus[.years] == 2025)
        // ⌘+ on the years: the months of the year on screen.
        model.visible[.years] = 2025
        model.step(zoomIn: true, currentStep: 5)
        #expect(model.level == .months)
        #expect(model.focus[.months] == 2025_05)
        model.select(.all, currentStep: 5)
        #expect(model.level == .all)
        // ⌘− in the grid only comes here at the densest step: the days.
        model.step(zoomIn: false, currentStep: densest)
        #expect(model.level == .days)
        #expect(model.snaps == 5)
    }

    /// Zooming into a year sends its key photo into its month's card, and a day's photo into its grid tile (SPEC §17.5).
    @Test func thePhotosTravelBetweenTheLevels() async throws {
        let (model, _) = try model()
        model.viewport = CGRect(x: 0, y: 0, width: 400, height: 800)
        model.select(.years, currentStep: 5)
        let year = try #require(model.summary.years.first { $0.id == 2026 })
        #expect(year.key.fileId == 1)
        model.photoFrames.report(year.key, frame: CGRect(x: 10, y: 100, width: 380, height: 285), on: .years)
        model.move(from: .years, by: 1, bucket: year, at: UnitPoint(x: 0.5, y: 0.2))
        #expect(model.level == .months)
        // The months are laid out: November's card shows the same photo.
        let november = try #require(model.summary.months.first { $0.id == 2026_11 })
        model.photoFrames.report(november.key, frame: CGRect(x: 10, y: 20, width: 185, height: 185), on: .months)
        await model.morphLaunched()
        if LibraryZoomHaptics.reduceMotion {
            // Reduce Motion: a cross-fade, nothing travels.
            #expect(model.morph == nil)
            return
        }
        let morph = try #require(model.morph)
        #expect(morph.flights.count == 1)
        #expect(morph.flights.first?.source.fileId == 1)
        #expect(morph.flights.first?.from == CGRect(x: 10, y: 100, width: 380, height: 285))
        #expect(morph.flights.first?.to == CGRect(x: 10, y: 20, width: 185, height: 185))
        #expect(morph.gridHoles.isEmpty)
        #expect(model.hidden == [1])
        model.finishMorph(morph.id)
        #expect(model.morph == nil)
        #expect(model.hidden.isEmpty)

        // A day's photo into the grid: it lands on its tile, which is painted over until then.
        model.select(.days, currentStep: 5)
        let day = try #require(model.summary.days.first { $0.id == 2025_05_01 })
        // Photo 5 is the first item of its day in display order.
        model.photoFrames.report(model.summary.items[0], frame: CGRect(x: 12, y: 300, width: 250, height: 250), on: .days)
        let tile = CGRect(x: 80, y: 400, width: 80, height: 80)
        model.gridTileFrame = { id in id == 5 ? tile : nil }
        model.move(from: .days, by: 1, bucket: day, photo: 5, at: UnitPoint(x: 0.3, y: 0.4))
        #expect(model.level == .all)
        await model.morphLaunched()
        let intoGrid = try #require(model.morph)
        #expect(intoGrid.flights.map(\.to) == [tile])
        #expect(intoGrid.gridHoles == [tile])
    }

    /// A new level change ends the flights of the last one at once.
    @Test func aNewLevelChangeEndsTheFlights() async throws {
        let (model, _) = try model()
        model.viewport = CGRect(x: 0, y: 0, width: 400, height: 800)
        model.select(.years, currentStep: 5)
        let year = try #require(model.summary.years.first)
        model.photoFrames.report(year.key, frame: CGRect(x: 0, y: 0, width: 300, height: 200), on: .years)
        model.move(from: .years, by: 1, bucket: year)
        model.photoFrames.report(year.key, frame: CGRect(x: 0, y: 0, width: 100, height: 100), on: .months)
        model.select(.all, currentStep: 5)
        await model.morphLaunched()
        #expect(model.morph == nil)
        #expect(model.hidden.isEmpty)
    }

    // MARK: When the summary is built

    /// In the grid a changed library costs nothing; the summary is built when a level opens, of what the grid shows then.
    @Test func theSummaryIsBuiltWhenALevelOpens() async throws {
        let defaults = try #require(UserDefaults(suiteName: "zoom-\(UUID().uuidString)"))
        let model = LibraryZoomModel(defaults: defaults)
        let old = [media(1, date(2025, 5, 1))]
        let items = [media(1, date(2025, 5, 1)), media(2, date(2026, 11, 3)), media(3, date(2026, 11, 20))]
        model.update(items: old, revision: 1, services: nil)
        model.update(items: items, revision: 2, services: nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.summary.items.isEmpty)

        model.gridTopItem = { 2 }
        model.select(.months, currentStep: densest)
        await model.opened()
        #expect(model.level == .months)
        #expect(model.summary.items == items)
        #expect(model.focus[.months] == 2026_11)

        // Back in the grid the summary is still the one of the grid: the next level opens at once.
        model.select(.all, currentStep: densest)
        model.leaveGrid(from: 1, at: .center, currentStep: densest)
        #expect(model.level == .days)
        #expect(model.focus[.days] == 2025_05_01)
    }

    /// While a level is shown it follows the library.
    @Test func aShownLevelFollowsTheLibrary() async throws {
        let (model, _) = try model()
        model.select(.years, currentStep: densest)
        #expect(model.level == .years)
        let items = [media(9, date(2020, 1, 1))]
        model.update(items: items, revision: 1, services: nil)
        let deadline = ContinuousClock.now + .seconds(20)
        while model.summary.items != items, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.summary.years.map(\.id) == [2020])
    }

    @Test func theLastOfSeveralChoicesIsTaken() async throws {
        let defaults = try #require(UserDefaults(suiteName: "zoom-\(UUID().uuidString)"))
        let model = LibraryZoomModel(defaults: defaults)
        model.update(items: [media(1, date(2025, 5, 1))], revision: 1, services: nil)
        model.select(.days, currentStep: densest)
        model.select(.years, currentStep: densest)
        await model.opened()
        #expect(model.level == .years)
    }

    /// The memories are worked out again when the library changed or the day did, not for every sync.
    @Test func memoriesAreKeyedOnTheLibrary() {
        let first = MemoriesStrip.loadKey(revision: 1, isShown: true)
        #expect(first == MemoriesStrip.loadKey(revision: 1, isShown: true))
        #expect(first != MemoriesStrip.loadKey(revision: 2, isShown: true))
        #expect(first != MemoriesStrip.loadKey(revision: 1, isShown: false))
    }
}

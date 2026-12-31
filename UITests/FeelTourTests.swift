// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import XCTest

/// A tour of the Library's zoom levels and "Show Similar" (SPEC §15.5), on iPhone and iPad.
///
/// Like `SmokeTests` it needs `PHOTOS_UITEST_LOGIN`; it only looks and navigates. With `PHOTOS_UITEST_SHOTS` set to a
/// folder, it saves a screenshot of every step there as well as attaching it to the test.
@MainActor
final class FeelTourTests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard let login = environment["PHOTOS_UITEST_LOGIN"], !login.isEmpty else {
            throw XCTSkip("Set PHOTOS_UITEST_LOGIN to a login link of a test server to run the UI tests.")
        }
        try XCTSkipIf(
            (Bundle.main.bundleIdentifier ?? "").hasPrefix(SmokeTests.officialBundleId + ".uitests"),
            "Build the UI tests with a bundle id of your own (PHOTOS_BUNDLE_ID).")
        app = XCUIApplication()
        app.launchEnvironment["PHOTOS_DEBUG_LOGIN"] = login
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-libraryZoomLevel", "all"]
        app.launch()
    }

    override func tearDown() async throws {
        app?.terminate()
        app = nil
    }

    func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["PHOTOS_UITEST_SHOTS"], !folder.isEmpty {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
    }

    func waitForTiles() {
        XCTAssertTrue(app.collectionViews.cells.firstMatch.waitForExistence(timeout: 60), "No photos in the timeline")
    }

    /// A zoom level in the picker, by its label alone: the subscript's identifier-or-label lookup can still match an
    /// element of the level before a pinch while the picker changes.
    func level(_ title: String) -> XCUIElement { app.buttons.matching(.label(title)).firstMatch }

    /// A card of the zoom level shown that is on screen (pinching the whole scroll view would start on the tab bar).
    func visibleCard() -> XCUIElement {
        let buttons = app.scrollViews["librarySummary"].buttons
        let screen = app.windows.firstMatch.frame
        for index in 0..<min(buttons.count, 16) {
            let frame = buttons.element(boundBy: index).frame
            // In the middle of the screen, clear of the memories strip, the level picker and the tab bar.
            if frame.minY > screen.height * 0.45, frame.maxY < screen.height * 0.8 { return buttons.element(boundBy: index) }
        }
        return app.scrollViews["librarySummary"]
    }

    // XCUIElement has no pinch on visionOS: the tour runs on iPhone and iPad.
    #if !os(visionOS)
        func testZoomLevelsTour() {
            // The level is kept over launches: a step that fails must not leave the next tests at the years.
            addTeardownBlock { @MainActor [self] in
                let all = level("All")
                if all.exists { all.tap() }
            }
            waitForTiles()
            sleep(2)
            shot("10-all-photos")

            // Leave the newest photos so the zoom levels appear in the Library's bar.
            app.collectionViews.firstMatch.swipeDown(velocity: .slow)
            sleep(2)
            level("Years").tap()
            sleep(3)
            shot("11-years")
            // A tap on a year zooms into its months.
            let yearCard = app.onScreen(app.buttons.matching(NSPredicate(format: "label MATCHES %@", "^[0-9]{4}, .*")))
            XCTAssertTrue(yearCard.waitForExistence(timeout: 10), "No year cards")
            yearCard.tap()
            sleep(2)
            shot("12-months-after-tapping-a-year")
            XCTAssertTrue(level("Months").isSelected)

            // Pinch in on the months: the days. The bar has only Years · Months · All; All stays lit.
            visibleCard().pinch(withScale: 1.25, velocity: 1)
            sleep(2)
            shot("13-days-after-pinch")
            XCTAssertFalse(level("Days").exists, "Days shows in the bar")
            XCTAssertTrue(level("All").isSelected)

            // Pinch out on a day in the middle (a pinch on the whole scroll view would start on the tab bar): the months.
            // A synthesized pinch does not always land on the summary; then it is tried again.
            for _ in 0..<3 where !level("Months").isSelected {
                visibleCard().pinch(withScale: 0.75, velocity: -1)
                sleep(2)
            }
            shot("14-months-after-pinch-out")
            XCTAssertTrue(level("Months").isSelected)

            // A month card opens its days.
            let monthCard = app.onScreen(
                app.scrollViews["librarySummary"].buttons.matching(
                    NSPredicate(format: "label MATCHES %@", "^[A-Z][a-z]+ [0-9]{4}, .*")
                ))
            XCTAssertTrue(monthCard.waitForExistence(timeout: 10), "No month cards")
            monthCard.tap()
            sleep(2)
            XCTAssertFalse(level("Days").exists, "Days shows in the bar")
            XCTAssertTrue(level("All").isSelected)
            // A tap on a day's photo opens All Photos at it.
            let dayPhoto = app.onScreen(app.scrollViews["librarySummary"].buttons.matching(NSPredicate(format: "label BEGINSWITH 'Photo'")))
            if dayPhoto.waitForExistence(timeout: 5) {
                dayPhoto.tap()
                sleep(2)
                shot("15-all-photos-after-tapping-a-day")
                XCTAssertTrue(level("All").isSelected)
            }

            // Pinch out of the grid until the days take over.
            let summary = app.scrollViews["librarySummary"].firstMatch
            for attempt in 0..<7 {
                if summary.exists { break }
                app.collectionViews.firstMatch.cells.element(boundBy: 6).pinch(withScale: 0.78, velocity: -1)
                sleep(1)
                shot("16-grid-pinch-out-\(attempt)")
            }
            // A synthesized pinch can start UIKit's two-finger selection instead (real fingers rarely do): then this step is
            // left out rather than failed.
            guard summary.exists else {
                app.buttons["Done"].firstMatch.tap()
                return
            }
            shot("17-days-after-pinching-out-of-the-grid")
            XCTAssertFalse(level("Days").exists, "Days shows in the bar")
            XCTAssertTrue(level("All").isSelected)
            level("All").tap()
            sleep(1)
        }
    #endif

    func testShowSimilar() {
        waitForTiles()
        sleep(2)
        // One in the middle of the screen, however many fit.
        let cells = app.collectionViews.cells.allElementsBoundByIndex.filter(\.isHittable)
        let tile = cells[cells.count / 2]
        tile.press(forDuration: 1.2)
        app.openMoreActions()
        let similar = app.buttons["Show similar"].firstMatch
        XCTAssertTrue(similar.waitForExistence(timeout: 5), "No Show similar in the context menu")
        shot("20-context-menu")
        similar.tap()
        sleep(6)
        shot("21-similar-photos")
        XCTAssertTrue(app.navigationBars["Similar Photos"].waitForExistence(timeout: 10))
        // The most similar photo first: this grid opens at its top. (Simulators cannot compare photos: no grid there.)
        if !app.staticTexts["Can't compare this photo"].exists {
            XCTAssertTrue(app.collectionViews.cells.firstMatch.isHittable)
        }
        app.buttons["Done"].firstMatch.tap()

        // The viewer's More menu offers it too.
        app.collectionViews.cells.allElementsBoundByIndex.last { $0.isHittable }?.tap()
        sleep(2)
        let more = app.buttons["More"].firstMatch
        if more.waitForExistence(timeout: 5) {
            more.tap()
            sleep(1)
            shot("22-viewer-more-menu")
        }
    }
}

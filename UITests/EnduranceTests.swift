// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import XCTest

#if os(iOS)
    /// A continuous 30-minute UI endurance run against a real test server (docs/TESTING.md, docs/PERFORMANCE.md Round 14).
    ///
    /// It exercises scrolling with rapid direction changes, zoom level changes (Years / Months / All), searching, opening
    /// and closing media, switching to Albums and back, favourite changes where possible, and background synchronization
    /// triggered by returning to the Library. XCTest records memory and CPU for the whole run and the test logs cycle
    /// timings; it does not run in pull-request CI because it needs a device/simulator, a real server and 30 minutes.
    ///
    /// Run: `TEST_RUNNER_PHOTOS_UITEST_LOGIN=… xcodebuild test … -only-testing:NextcloudPhotosUITests/EnduranceTests`.
    /// Set `PHOTOS_UITEST_ENDURANCE_SECONDS` to a smaller value for a smoke check of the harness (the default is 1800 s).
    @MainActor
    final class EnduranceTests: XCTestCase {
        var app: XCUIApplication!

        override func setUp() async throws {
            continueAfterFailure = true
            let environment = ProcessInfo.processInfo.environment
            guard let login = environment["PHOTOS_UITEST_LOGIN"], !login.isEmpty else {
                throw XCTSkip("Set PHOTOS_UITEST_LOGIN to a login link of a test server to run the endurance test.")
            }
            let runner = Bundle.main.bundleIdentifier ?? ""
            try XCTSkipIf(
                runner.hasPrefix(SmokeTests.officialBundleId + ".uitests"),
                "Build the UI tests with a bundle id of your own (PHOTOS_BUNDLE_ID).")
            app = XCUIApplication()
            app.launchEnvironment["PHOTOS_DEBUG_LOGIN"] = login
            app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            app.launch()
        }

        override func tearDown() async throws {
            app?.terminate()
            app = nil
        }

        var tiles: XCUIElementQuery { app.collectionViews.cells }

        func pause(_ seconds: TimeInterval) {
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }

        func waitForTimeline(timeout: TimeInterval = 240) {
            XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: timeout), "No photos in the timeline")
        }

        func tapTab(_ name: String) -> Bool {
            let tab = app.tabButton(name)
            guard tab.waitForExistence(timeout: 2), tab.isHittable else { return false }
            tab.tap()
            return true
        }

        func openZoomLevel(_ label: String) {
            let button = app.buttons[label].firstMatch
            if button.waitForExistence(timeout: 2), button.isHittable { button.tap() }
        }

        func exerciseCycle(_ cycle: Int) {
            let grid = app.collectionViews.firstMatch
            // Fast scrolling in both directions with abrupt reversals.
            for _ in 0..<3 where grid.exists { grid.swipeUp(velocity: .fast) }
            pause(0.25)
            for _ in 0..<3 where grid.exists { grid.swipeDown(velocity: .fast) }
            pause(0.25)

            // Year/month/all zoom transitions.
            if cycle % 4 == 0 {
                openZoomLevel("Years")
                pause(0.6)
                openZoomLevel("Months")
                pause(0.6)
                openZoomLevel("All Photos")
                pause(0.4)
            }

            // Open and close the viewer; play a video when the first tile is one.
            if cycle % 5 == 0, tiles.firstMatch.exists {
                tiles.firstMatch.tap()
                let close = app.buttons["Close"].firstMatch
                if close.waitForExistence(timeout: 8) {
                    pause(0.8)
                    if app.buttons["Play"].firstMatch.exists { app.buttons["Play"].firstMatch.tap(); pause(1) }
                    // Favourite and unfavourite where the viewer exposes the control (labels are localized in other runs).
                    let favorite = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'favorite'")).firstMatch
                    if favorite.exists, favorite.isHittable {
                        favorite.tap()
                        pause(0.5)
                        if favorite.exists, favorite.isHittable { favorite.tap(); pause(0.4) }
                    }
                    close.tap()
                    _ = app.buttons["Info"].firstMatch.waitForNonExistence(timeout: 8)
                }
            }

            // Search and come back to the Library.
            if cycle % 6 == 2, tapTab("Search") {
                let field = app.searchFields.firstMatch
                if field.waitForExistence(timeout: 3) {
                    field.tap()
                    field.typeText("a")
                    pause(0.8)
                }
                _ = tapTab("Library")
                pause(0.5)
            }

            // Albums tab and back.
            if cycle % 7 == 3, tapTab("Collections") {
                pause(0.7)
                _ = tapTab("Library")
                pause(0.5)
            }

            // Pull to refresh/background sync every cycle.
            if cycle % 3 == 0, grid.exists {
                app.swipeDown(velocity: .slow)
            }
        }

        func testThirtyMinuteEndurance() {
            let environment = ProcessInfo.processInfo.environment
            let seconds = Double(environment["PHOTOS_UITEST_ENDURANCE_SECONDS"] ?? "") ?? 1800
            let duration = max(seconds, 1)
            waitForTimeline()
            pause(5)
            let options = XCTMeasureOptions()
            options.iterationCount = 1
            let metrics: [any XCTMetric] = [
                XCTClockMetric(), XCTMemoryMetric(application: app), XCTCPUMetric(application: app),
            ]
            measure(metrics: metrics, options: options) {
                let started = Date()
                let deadline = started.addingTimeInterval(duration)
                var cycle = 0
                while Date() < deadline {
                    let cycleStarted = Date()
                    exerciseCycle(cycle)
                    cycle += 1
                    let elapsed = Date().timeIntervalSince(started)
                    let cycleMs = Date().timeIntervalSince(cycleStarted) * 1000
                    let line =
                        "ENDURANCE cycle=\(cycle) elapsed=\(String(format: "%.1f", elapsed))s cycle_ms=\(String(format: "%.0f", cycleMs))\n"
                    let attachment = XCTAttachment(string: line)
                    attachment.name = "endurance-cycle-\(cycle)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                    if !tiles.firstMatch.exists {
                        XCTFail("The timeline disappeared during endurance cycle \(cycle)")
                        break
                    }
                }
                XCTAssertGreaterThanOrEqual(cycle, 1, "The endurance loop did not run")
            }
        }
    }
#endif

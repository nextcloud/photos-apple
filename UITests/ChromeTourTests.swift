// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import XCTest

#if os(iOS)
    /// The app's chrome on iPhone (SPEC §17.3): the selection bar that the tab bar morphs into, the tab bar that minimises
    /// while scrolling, the progress accessory above it, and the screens around the grid. Needs `PHOTOS_UITEST_LOGIN`;
    /// with `PHOTOS_UITEST_SHOTS` the screenshots are written there too. Nothing on the server changes (the selection is
    /// only made and dropped, the accessory plays a made-up activity: `PHOTOS_DEBUG_ACTIVITY`).
    @MainActor
    final class ChromeTourTests: XCTestCase {
        var app: XCUIApplication!

        func launch(activity: String? = nil) throws {
            let environment = ProcessInfo.processInfo.environment
            guard let login = environment["PHOTOS_UITEST_LOGIN"], !login.isEmpty else {
                throw XCTSkip("Set PHOTOS_UITEST_LOGIN to a login link of a test server to run the UI tests.")
            }
            try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "The tour is the iPhone's.")
            continueAfterFailure = true
            app = XCUIApplication()
            app.launchEnvironment["PHOTOS_DEBUG_LOGIN"] = login
            if let activity { app.launchEnvironment["PHOTOS_DEBUG_ACTIVITY"] = activity }
            app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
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
                try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appending(path: "\(name).png"))
            }
        }

        func pause(_ seconds: TimeInterval) {
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }

        var tiles: XCUIElementQuery { app.collectionViews.cells }

        func waitForTimeline() {
            XCTAssertTrue(tiles.element(boundBy: 6).waitForExistence(timeout: 60), "No photos in the timeline")
            pause(2)
        }

        func tab(_ name: String) {
            let button = app.tabButton(name)
            XCTAssertTrue(button.waitForExistence(timeout: 10), "No tab \(name)")
            button.tap()
            pause(2)
        }

        /// Select → the tab bar becomes the selection bar; Done → back.
        func testSelectionBarMorph() throws {
            try launch()
            waitForTimeline()
            shot("chrome-01-library")
            // Tiles in the middle of the screen: a tap on one outside would scroll the grid to it. Photos of one moment
            // share a label, so each tile is taken by its frame, not by its label.
            let middle = app.windows.firstMatch.frame.insetBy(dx: 0, dy: 200)
            var seen = Set<String>()
            let onScreen = tiles.allElementsBoundByIndex.filter { element in
                let frame = element.frame
                return middle.contains(frame) && seen.insert("\(Int(frame.minX)),\(Int(frame.minY))").inserted
            }
            XCTAssertGreaterThanOrEqual(onScreen.count, 4, "Too few photos on screen")
            func tile(_ index: Int) -> XCUIElement { onScreen[index] }
            app.navigationBars.buttons["Select"].firstMatch.tap()
            // The tab bar turning into the bar, caught on the way.
            shot("chrome-02a-select-morphing")
            pause(0.1)
            shot("chrome-02b-select-morphing")
            pause(1.2)
            shot("chrome-02-select-empty")
            XCTAssertTrue(app.otherElements["selection-action-bar"].firstMatch.exists, "No selection bar")
            tile(0).tap()
            // The capsule splitting into Share, the count and the actions.
            shot("chrome-02c-select-splitting")
            for index in 1...2 { tile(index).tap() }
            pause(1)
            shot("chrome-03-select-3")
            XCTAssertTrue(app.staticTexts["3 selected"].firstMatch.exists, "No rolling count in the selection bar")
            XCTAssertTrue(app.buttons["Add to album"].firstMatch.exists, "No Add to album in the selection bar")
            tile(3).tap()
            pause(1)
            shot("chrome-04-select-4")
            XCTAssertTrue(app.buttons["More"].firstMatch.exists, "No More menu in the selection bar")
            // Unselecting every photo melts the bar back into its one capsule.
            for index in 0...3 { tile(index).tap() }
            pause(1.2)
            shot("chrome-05b-select-emptied")
            if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
            pause(1.2)
            shot("chrome-06-select-done")
            XCTAssertTrue(app.tabButton("Library").waitForExistence(timeout: 5), "The tab bar did not come back")
        }

        /// The Library's bottom bar (SPEC §17.5, issue #46), the native tab bar and its zoom accessory as in Apple
        /// Photos: at the newest photos the tabs Library · Collections · Search in the system's Liquid Glass; scrolling
        /// away from them, the native tab bar minimizes to the open tab and Search, and the accessory shows the zoom
        /// levels Years · Months · All between them, on its glass with a sliding glass capsule for the chosen level.
        /// Needs more photos than two screens.
        func testTabBarMinimizes() throws {
            try launch()
            waitForTimeline()
            // The Library opens at its bottom (the newest photos): the tabs show, no zoom levels.
            XCTAssertTrue(app.tabButton("Library").isHittable, "No Library at the bottom")
            XCTAssertTrue(app.tabButton("Collections").isHittable, "No Collections at the bottom")
            XCTAssertTrue(app.tabButton("Search").isHittable, "No Search at the bottom")
            XCTAssertFalse(app.buttons["Years"].firstMatch.isHittable, "The zoom levels show at the bottom")
            shot("chrome-11-tabbar-back")
            // The older photos are above, reached by dragging down: the tab bar minimizes and the zoom levels show.
            app.collectionViews.firstMatch.swipeDown(velocity: .slow)
            XCTAssertTrue(app.buttons["Years"].firstMatch.waitForExistence(timeout: 5), "The zoom levels did not show")
            pause(1)
            XCTAssertTrue(app.tabButton("Library").isHittable, "No Library while scrolling")
            XCTAssertFalse(app.tabButton("Collections").exists, "The tab bar did not minimize")
            XCTAssertTrue(app.buttons["Years"].firstMatch.isHittable, "The zoom levels left while scrolling")
            XCTAssertTrue(app.buttons["Months"].firstMatch.isHittable, "No Months while scrolling")
            XCTAssertTrue(app.buttons["All"].firstMatch.isHittable, "No All while scrolling")
            XCTAssertFalse(app.buttons["Days"].firstMatch.exists, "Days shows in the bar")
            XCTAssertTrue(app.tabButton("Search").isHittable, "Search left while scrolling")
            shot("chrome-10-tabbar-minimized")
            // Back at the newest photos the tab bar expands again and the zoom levels go.
            for _ in 0..<3 { app.collectionViews.firstMatch.swipeUp(velocity: .fast) }
            XCTAssertTrue(
                app.tabButton("Collections").waitForExistence(timeout: 5), "The tab bar did not come back at the bottom")
            XCTAssertFalse(app.buttons["Years"].firstMatch.isHittable, "The zoom levels stayed at the bottom")
            shot("chrome-11-tabbar-back")
        }

        /// All while All Photos is shown, and Library while the Library is shown, go to the newest photos; the native
        /// tab bar expands again and the zoom levels go (SPEC §17.5).
        func testBackToTheNewestPhotos() throws {
            try launch()
            waitForTimeline()
            let grid = app.collectionViews.firstMatch
            for _ in 0..<3 { grid.swipeDown(velocity: .fast) }
            pause(1.5)
            shot("chrome-12-scrolled-far")
            XCTAssertTrue(app.buttons["All"].firstMatch.isSelected)
            app.buttons["All"].firstMatch.tap()
            app.watchBottomBars(2)
            XCTAssertTrue(app.bottomBarsShown.tabs, "All did not go to the newest photos")
            shot("chrome-13-newest-by-all")
            // A little away the open tab is still there: Library goes the rest of the way.
            grid.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).press(
                forDuration: 0.05, thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.47)),
                withVelocity: .slow, thenHoldForDuration: 0.3)
            pause(1)
            func newestEdge() -> CGFloat { tiles.allElementsBoundByIndex.map(\.frame.maxY).max() ?? 0 }
            let away = newestEdge()
            app.tabButton("Library").tap()
            pause(1.5)
            XCTAssertLessThan(newestEdge(), away - 10, "Library did not go to the newest photos")
            shot("chrome-14-newest-by-library")
            // From the years as well. The minimized tab bar brings the open tab and Search; a tap on its tab expands
            // the tabs, and Collections is one tap away from there.
            grid.swipeDown(velocity: .fast)
            pause(1.5)
            app.buttons["Years"].firstMatch.tap()
            app.watchBottomBars(1.5)
            shot("chrome-15-years")
            app.tabButton("Library").tap()
            pause(1.5)
            app.tabButton("Collections").tap()
            app.watchBottomBars(1.5)
            XCTAssertTrue(app.buttons["collections-add"].firstMatch.exists, "Collections did not open")
            shot("chrome-16-collections")
            app.tabButton("Library").tap()
            app.watchBottomBars(1.5)
            app.buttons["All"].firstMatch.tap()
            pause(1.5)
        }

        /// Favorites is a timeline inside the Collections tab: the zoom levels show in the tab bar's accessory there too,
        /// while the tab bar minimizes to the Collections tab and Search. Needs favorites on the test server.
        func testFavoritesHaveOneBar() throws {
            try launch()
            waitForTimeline()
            app.openCollections()
            app.buttons["Favorites"].firstMatch.tap()
            app.watchBottomBars(3)
            shot("chrome-17-favorites")
            try XCTSkipUnless(app.collectionViews.firstMatch.exists, "No favorites on this server.")
            app.collectionViews.firstMatch.swipeDown(velocity: .fast)
            app.watchBottomBars(1.5)
            let bars = app.bottomBarsShown
            XCTAssertTrue(bars.levels, "No zoom levels in Favorites while scrolling")
            XCTAssertFalse(bars.tabs, "The tab bar did not minimize in Favorites")
            shot("chrome-18-favorites-scrolled")
        }

        /// The accessory with a made-up backup: above the tab bar, beside the minimised one, its end, and a tap.
        func testActivityAccessory() throws {
            try launch(activity: "backup")
            waitForTimeline()
            let accessory = app.buttons["activity-accessory"].firstMatch
            XCTAssertTrue(accessory.waitForExistence(timeout: 20), "No accessory above the tab bar")
            pause(4)
            shot("chrome-20-accessory-expanded")
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
            pause(1.5)
            shot("chrome-21-accessory-inline")
            app.collectionViews.firstMatch.swipeDown(velocity: .slow)
            pause(1)
            // The made-up backup runs about 20 seconds, then shows its check mark.
            let done = app.buttons["Backup up to date"].firstMatch
            XCTAssertTrue(done.waitForExistence(timeout: 40), "The accessory did not show the finished backup")
            shot("chrome-22-accessory-done")
            done.tap()
            pause(2)
            shot("chrome-23-accessory-opened-backup")
        }

        /// The accessory while uploading, opened as the uploads list.
        func testUploadAccessory() throws {
            try launch(activity: "upload")
            waitForTimeline()
            let accessory = app.buttons["activity-accessory"].firstMatch
            XCTAssertTrue(accessory.waitForExistence(timeout: 20), "No accessory above the tab bar")
            pause(5)
            shot("chrome-24-accessory-upload")
        }

        /// The screens the grid does not own, edge to edge under the bars.
        func testOtherScreens() throws {
            try launch()
            waitForTimeline()
            tab("Collections")
            shot("chrome-30-collections")
            // Places opens on its map (SPEC §19.1): no row of its own for the map any more.
            for (row, name) in [("People", "people"), ("Places", "places"), ("Memories", "memories")] {
                let link = app.buttons[row].firstMatch
                guard link.waitForExistence(timeout: 5) else { continue }
                link.tap()
                pause(4)
                if name != "places" { app.swipeUp(velocity: .slow) }
                pause(1)
                shot("chrome-31-\(name)")
                app.navigationBars.buttons.element(boundBy: 0).tap()
                pause(1)
            }
            app.swipeUp()
            let backup = app.buttons["Backup"].firstMatch
            if backup.waitForExistence(timeout: 5) {
                backup.tap()
                pause(3)
                shot("chrome-32-backup")
                app.navigationBars.buttons.element(boundBy: 0).tap()
                pause(1)
            }
            // The tab bar is small while the overview is scrolled down (the system's), with Search beside it.
            shot("chrome-32-collections-scrolled")
            app.swipeDown()
            pause(1)
            tab("Search")
            shot("chrome-33-search")
            app.openSettings()
            app.swipeUp(velocity: .slow)
            pause(1)
            shot("chrome-34-settings")
        }
    }
#endif

// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import XCTest

/// Smoke tests of the running app against a real server (see docs/TESTING.md).
///
/// They need a Debug build (the debug login) and a test server with at least one photo, and only run when
/// `PHOTOS_UITEST_LOGIN` holds a login link: `nc://login/server:<url>&user:<user>&password:<app password>`
/// (with xcodebuild: `TEST_RUNNER_PHOTOS_UITEST_LOGIN=…`). They only look and navigate; a test that needs a library of
/// its own uploads a few photos dated across days into a folder of its own and removes the folder again (`TestServer`).
///
/// CI runs them on an iPhone simulator against a fresh server with Nextcloud's sample photos (`ui-smoke` in
/// .github/workflows/ci.yml), so they must not depend on the day they run nor on more than a few photos. Every step is
/// attached as a screenshot; with `PHOTOS_UITEST_SHOTS=<directory>` the screenshots are also written there.
///
/// The tests find things by role, by their English labels and by the few accessibility identifiers the app has.
@MainActor
final class SmokeTests: XCTestCase {
    /// The official bundle id: its container may hold a real account, which the debug login would not replace.
    static let officialBundleId = "com.nextcloud.ncphotos"
    static let wait: TimeInterval = 60
    /// The first photos of a run: a fresh test server (CI) makes their previews on the first request.
    static let firstPhotosWait: TimeInterval = 180

    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard let login = environment["PHOTOS_UITEST_LOGIN"], !login.isEmpty else {
            throw XCTSkip("Set PHOTOS_UITEST_LOGIN to a login link of a test server to run the UI tests.")
        }
        // The runner is `<app bundle id>.uitests.xctrunner`.
        let runner = Bundle.main.bundleIdentifier ?? ""
        try XCTSkipIf(
            runner.hasPrefix(Self.officialBundleId + ".uitests"),
            "Build the UI tests with a bundle id of your own (PHOTOS_BUNDLE_ID), not \(Self.officialBundleId).")
        // CI's simulator can start in landscape, where the iPhone's tab bar is a bar at the side; the smoke tests check
        // the portrait layout.
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchEnvironment["PHOTOS_DEBUG_LOGIN"] = login
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
    }

    override func tearDown() async throws {
        app?.terminate()
        app = nil
    }

    /// A screenshot of the step, attached to the result and written to `PHOTOS_UITEST_SHOTS` when it is set.
    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let path = ProcessInfo.processInfo.environment["PHOTOS_UITEST_SHOTS"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: folder.appending(path: "smoke-\(name).png"))
    }

    /// Waits until one of the elements exists.
    private func waitForAny(_ elements: [XCUIElement], timeout: TimeInterval = SmokeTests.wait) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if elements.contains(where: \.exists) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return false
    }

    /// Photo tiles: buttons in the grid on the Mac, cells on iOS.
    private var tiles: XCUIElementQuery {
        #if os(macOS)
            app.collectionViews.buttons
        #else
            app.collectionViews.cells
        #endif
    }

    private func waitForTimeline(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            tiles.firstMatch.waitForExistence(timeout: Self.firstPhotosWait),
            "No photo appeared in the timeline (login or first sync failed?)",
            file: file, line: line)
    }

    /// Waits until the first sync is through ("Loading your library — 9" over the grid is gone).
    private func waitForFirstSync() {
        let loading = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Loading your library'")).firstMatch
        XCTAssertTrue(loading.waitForNonExistence(timeout: Self.wait), "The first sync did not finish")
    }

    func testLaunchShowsTheTimeline() {
        waitForTimeline()
        XCTAssertGreaterThan(tiles.count, 0)
        shot("library")
    }

    /// The collection view may keep off-screen cells in its accessibility tree. Existence alone does not mean that
    /// a tile is visible or tappable, especially when the Library opens at the newest photos (the bottom of the grid).
    private func waitForHittableTile() -> XCUIElement? {
        let deadline = Date().addingTimeInterval(Self.wait)
        repeat {
            let visible = tiles.allElementsBoundByIndex.filter(\.isHittable)
            if !visible.isEmpty { return visible[visible.count / 2] }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        return nil
    }

    func testOpeningAndClosingTheViewer() throws {
        waitForTimeline()
        let tile = try XCTUnwrap(waitForHittableTile(), "No photo tile became hittable")
        XCTAssertTrue(tile.isHittable, "No visible photo to open")
        XCTContext.runActivity(named: "Open visible tile: \(tile.label)") { _ in
            shot("viewer-source")
            #if os(macOS)
                tile.click()
            #else
                tile.tap()
            #endif
        }
        // The viewer's toolbar has an Info button; the grid has none.
        let info = app.buttons["Info"].firstMatch
        XCTAssertTrue(info.waitForExistence(timeout: Self.wait), "The viewer did not open")
        shot("viewer")

        #if os(macOS)
            app.typeKey(.escape, modifierFlags: [])
        #else
            app.buttons["Close"].firstMatch.tap()
        #endif
        XCTAssertTrue(info.waitForNonExistence(timeout: Self.wait), "The viewer did not close")
        XCTAssertTrue(tiles.firstMatch.exists)
        shot("viewer-closed")
    }

    func testSwitchingToAlbums() throws {
        waitForTimeline()
        #if os(macOS)
            let row = app.outlines.staticTexts["Albums"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: Self.wait), "No Albums row in the sidebar")
            row.click()
        #else
            // iPad: sidebar or tab bar. iPhone: the tab is not in the tab bar by default, so the deep link opens it.
            let tab = app.tabButton("Albums")
            if tab.exists && tab.isHittable {
                tab.tap()
            } else {
                app.open(try XCTUnwrap(URL(string: "nextcloudphotos://albums")))
            }
        #endif
        // The Albums screen is titled "Albums"; with albums it shows them, without it says that there are none.
        let title = app.navigationBars["Albums"].firstMatch
        let windowTitle = app.windows["Albums"].firstMatch
        let heading = app.staticTexts["Albums"].firstMatch
        XCTAssertTrue(waitForAny([title, windowTitle, heading]), "The Albums screen did not appear")
        shot("albums")
    }

    #if os(iOS)
        private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

        /// Opens a link of the app; the system may ask first.
        private func open(_ route: String) throws {
            app.open(try XCTUnwrap(URL(string: "nextcloudphotos://\(route)")))
            let confirm = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"].firstMatch
            if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        }

        /// The iPhone's Library has the native tab bar with the zoom picker in its accessory (SPEC §17.5, issue #46):
        /// the tabs Library, Collections and Search at its newest photos, and a freshly opened Library (at its newest
        /// photos) does not show the zoom levels, not during the first sync either. The sample library fits on the screen,
        /// so the test uploads a few photos dated across days first: only a library with older photos can scroll away.
        func testOneBottomBar() async throws {
            try XCTSkipUnless(isPhone, "The bars are the iPhone's.")
            var seen = app.watchBottomBars(4)
            waitForTimeline()
            seen.levels = app.watchBottomBars(4).levels || seen.levels
            XCTAssertFalse(seen.levels, "The zoom levels showed in a Library nobody has scrolled")
            XCTAssertTrue(app.bottomBarsShown.tabs, "No tab bar at the newest photos")
            shot("bars-opened")
            let login = ProcessInfo.processInfo.environment["PHOTOS_UITEST_LOGIN"] ?? ""
            let folder = "Photos/UI test one bar \(UUID().uuidString.prefix(8))"
            let server = try XCTUnwrap(TestServer(login: login, folder: folder), "PHOTOS_UITEST_LOGIN is not a login link")
            addTeardownBlock { try? await server.removeFolder() }
            for index in 0..<24 {
                try await server.upload(
                    TestServer.jpeg(hue: CGFloat(index) / 24), name: "bar-\(index + 1).jpg", contentType: "image/jpeg",
                    age: index * 86_400)
            }
            app.openSettings(page: "accounts")
            let sync = app.buttons["Sync now"].firstMatch
            for _ in 0..<4 where !(sync.exists && sync.isHittable) { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(sync.waitForExistence(timeout: 10), "No Sync now in Settings")
            let ready = Date().addingTimeInterval(Self.wait)
            while !(sync.exists && sync.isEnabled) && Date() < ready {
                try await Task.sleep(for: .milliseconds(200))
            }
            XCTAssertTrue(sync.isEnabled && sync.isHittable, "Sync now stayed disabled or off-screen")
            sync.tap()
            let done = app.buttons["settings-done"].firstMatch
            if !done.exists { app.navigationBars.buttons.firstMatch.tap() }
            XCTAssertTrue(done.waitForExistence(timeout: 5), "No Done on the first screen of Settings")
            done.tap()
            // The sample library can already contain a photo dated Today. The test uploads on consecutive days,
            // so wait for the next-most-recent day rather than accepting the pre-existing Today header.
            XCTAssertTrue(
                app.staticTexts["Yesterday"].firstMatch.waitForExistence(timeout: Self.wait),
                "The uploaded photos did not arrive in the timeline")
            // Scrolling away from the newest photos: the tab bar minimizes and the zoom levels show between its open
            // tab and Search.
            app.collectionViews.firstMatch.swipeDown(velocity: .fast)
            app.watchBottomBars(2)
            let scrolled = app.bottomBarsShown
            XCTAssertTrue(scrolled.levels, "The zoom levels did not show after scrolling")
            XCTAssertFalse(scrolled.tabs, "The tab bar did not minimize after scrolling")
            shot("bars-scrolled")
            for _ in 0..<3 { app.collectionViews.firstMatch.swipeUp(velocity: .fast) }
            app.watchBottomBars(2)
            XCTAssertTrue(app.bottomBarsShown.tabs, "The tab bar did not come back")
            XCTAssertFalse(app.bottomBarsShown.levels, "The zoom levels stayed at the bottom")
            shot("bars-back")
        }

        /// The Collections tab (iPhone): its "+" menu is there, and it scrolls.
        func testCollections() throws {
            try XCTSkipUnless(isPhone, "The Collections tab is the iPhone's.")
            waitForTimeline()
            let tab = app.tabButton("Collections")
            XCTAssertTrue(tab.waitForExistence(timeout: 10), "No Collections tab")
            tab.tap()
            let add = app.buttons["collections-add"].firstMatch
            XCTAssertTrue(add.waitForExistence(timeout: 10), "The Collections tab did not appear")
            shot("collections")
            app.swipeUp()
            XCTAssertEqual(app.state, .runningForeground)
            // The link, not the tab: the tab bar may have minimised while the list scrolled.
            try open("library")
            XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10), "Back in the Library, no photos")
        }

        /// Settings is a sheet from the account button, and Done closes it.
        func testSettingsSheet() {
            waitForTimeline()
            app.openSettings()
            shot("settings")
            app.buttons["settings-done"].firstMatch.tap()
            XCTAssertTrue(app.buttons["settings-done"].firstMatch.waitForNonExistence(timeout: 10), "Settings did not close")
            XCTAssertTrue(app.accountMenu.waitForExistence(timeout: 10), "Not back in the Library")
        }

        /// The Library's filter menu: Favorites shows a chip under the title, and the chip clears the filter again.
        func testFilterMenu() {
            waitForTimeline()
            waitForFirstSync()
            let filter = app.buttons["library-filter"].firstMatch
            XCTAssertTrue(filter.waitForExistence(timeout: 10), "No filter menu")
            filter.tap()
            let favorites = app.buttons["Favorites"].firstMatch
            XCTAssertTrue(favorites.waitForExistence(timeout: 10), "No Favorites in the filter menu")
            shot("filter-menu")
            favorites.tap()
            let chip = app.buttons["Remove filter Favorites"].firstMatch
            // iOS replaces the entries of an open menu when the screen under it is drawn again, as when photos arrive, and
            // a tap at that moment does nothing: the menu is still open then, and is tapped once more.
            if !chip.waitForExistence(timeout: 5), favorites.exists { favorites.tap() }
            XCTAssertTrue(chip.waitForExistence(timeout: 10), "No Favorites chip under the title")
            shot("filter-favorites")
            chip.tap()
            XCTAssertTrue(chip.waitForNonExistence(timeout: 10), "The chip did not clear the filter")
            XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 10), "No photos after clearing the filter")
        }

        /// Clean up opens with its sections, and a section opens its review screen.
        func testCleanUp() throws {
            waitForTimeline()
            try open("cleanUp")
            let largeVideos = app.buttons["cleanUp.largeVideos"].firstMatch
            XCTAssertTrue(largeVideos.waitForExistence(timeout: Self.wait), "Clean up did not open")
            XCTAssertTrue(app.buttons["cleanUp.duplicates"].exists, "No Duplicates in Clean up")
            shot("cleanup")
            largeVideos.tap()
            XCTAssertTrue(largeVideos.waitForNonExistence(timeout: 10), "Large videos did not open")
            shot("cleanup-large-videos")
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(largeVideos.waitForExistence(timeout: 10), "Back did not return to Clean up")
        }
    #endif
}

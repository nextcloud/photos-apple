// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import XCTest

/// A tour of the Apple TV app with the Siri Remote (SPEC §15.3) against a test server: home, a memory, the viewer, a
/// slideshow, albums and settings. Runs like the iPhone smoke tests (docs/TESTING.md): only with `PHOTOS_UITEST_LOGIN`,
/// never with the official bundle id. Screenshots are attached, and written to `PHOTOS_SHOTS_DIR` when it is set.
@MainActor
final class TVTourTests: XCTestCase {
    /// The official TV bundle id: its container may hold a real account, which the debug login would not replace.
    static let officialBundleId = "com.nextcloud.ncphotos.tv"
    let remote = XCUIRemote.shared
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        let environment = ProcessInfo.processInfo.environment
        guard let login = environment["PHOTOS_UITEST_LOGIN"], !login.isEmpty else {
            throw XCTSkip("Set PHOTOS_UITEST_LOGIN to a login link of a test server to run the UI tests.")
        }
        let runner = Bundle.main.bundleIdentifier ?? ""
        try XCTSkipIf(
            runner.hasPrefix(Self.officialBundleId + ".uitests"),
            "Build the UI tests with a bundle id of your own (PHOTOS_BUNDLE_ID), not com.nextcloud.ncphotos.")
        app = XCUIApplication()
        app.launchEnvironment["PHOTOS_DEBUG_LOGIN"] = login
        // No family slideshow banner: the tour starts on the memories (an argument domain, the setting stays).
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-tvFamilyAlbum", ""]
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
        if let directory = ProcessInfo.processInfo.environment["PHOTOS_SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(filePath: directory).appending(path: "tv-tour-\(name).png"))
        }
    }

    func press(_ button: XCUIRemote.Button, times: Int = 1, wait: TimeInterval = 0.8) {
        for _ in 0..<times {
            remote.press(button)
            Thread.sleep(forTimeInterval: wait)
        }
    }

    func testTour() {
        XCTAssertTrue(app.staticTexts["Memories"].waitForExistence(timeout: 60), "the home screen shows memories")
        Thread.sleep(forTimeInterval: 3)
        // Into the memories shelf; the menu of the views is above it, for an account where they differ.
        press(.down)
        if app.buttons["tv-library-scope"].exists { press(.down) }
        shot("01-home-focus")
        // A memory: its photos and Play.
        press(.select, wait: 3)
        shot("02-memory")
        press(.down, wait: 1.5)
        shot("03-memory-grid-focus")
        // The viewer: next photo, details.
        press(.select, wait: 3)
        shot("04-viewer")
        press(.right, wait: 2.5)
        shot("05-viewer-next")
        press(.select, wait: 1.5)
        shot("06-viewer-info")
        // Play/Pause on a photo: a slideshow from here.
        press(.playPause, wait: 4)
        shot("07-slideshow")
        press(.playPause, wait: 1.5)
        shot("08-slideshow-paused")
        press(.menu, wait: 1.5)
        press(.menu, wait: 1.5)
        press(.menu, wait: 2)
        // Albums tab.
        press(.menu, wait: 1.5)
        press(.right, wait: 3)
        shot("09-albums")
        press(.down, wait: 1.5)
        shot("10-albums-focus")
        press(.select, wait: 4)
        shot("11-album")
        press(.menu, wait: 1.5)
        press(.menu, wait: 1.5)
        // Settings tab.
        press(.right, wait: 3)
        shot("12-settings")
        XCTAssertTrue(app.staticTexts["Nextcloud"].exists || app.buttons["Log Out"].exists, "the settings show the account")
    }

    /// "My Photos" and "All Photos" with the Siri Remote (SPEC §23): the menu above the shelves, the library's grid and
    /// Settings. Needs an account whose library has photos others shared; ends with the view it began with.
    func testLibraryScope() throws {
        XCTAssertTrue(app.staticTexts["Memories"].waitForExistence(timeout: 90), "the home screen shows memories")
        Thread.sleep(forTimeInterval: 4)
        let menu = app.buttons["tv-library-scope"].firstMatch
        try XCTSkipUnless(menu.exists, "Both views of this account have the same photos.")
        let first = try XCTUnwrap(menu.value as? String)
        press(.down)
        shot("scope-01-home")
        XCTAssertTrue(isFocused(menu), "the menu is the first stop below the tabs")
        choose("My Photos", from: menu)
        shot("scope-03-home-mine")
        XCTAssertEqual(menu.value as? String, "My Photos")
        XCTAssertTrue(isFocused(menu), "the focus stays where it was")
        // The library's grid has the same menu and follows it: Show All is above the last cards of the Recent shelf.
        press(.down, times: 8, wait: 0.4)
        press(.right, times: 3, wait: 0.5)
        press(.up)
        shot("scope-04-shelves-mine")
        press(.select, wait: 3)
        shot("scope-05-grid-mine")
        XCTAssertTrue(app.staticTexts["Library"].exists && menu.exists, "the library's grid has the menu")
        press(.menu, wait: 1.5)
        // Settings.
        press(.menu, wait: 1.5)
        press(.right, times: 2, wait: 1.5)
        shot("scope-06-settings")
        XCTAssertTrue(app.staticTexts["Photos Shown"].exists || app.buttons["Photos Shown"].exists, "the settings have the choice")
        // Back to how it was.
        press(.left, times: 2, wait: 1.5)
        press(.down)
        if !isFocused(menu) { press(.up, times: 12, wait: 0.3) }
        if !isFocused(menu) { press(.down) }
        XCTAssertTrue(isFocused(menu), "the menu can be reached again")
        choose("All Photos", from: menu)
        shot("scope-07-home-all")
        if first != "All Photos" { choose(first, from: menu) }
    }

    /// The system's menu button and the rows of its menu have the focus on something inside them.
    func isFocused(_ element: XCUIElement) -> Bool {
        element.hasFocus || element.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch.exists
    }

    /// Opens the menu that has the focus and clicks the item.
    func choose(_ title: String, from menu: XCUIElement) {
        press(.select, wait: 1.5)
        shot("scope-02-menu")
        let item = app.cells.containing(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\(title) is in the menu")
        for direction in [XCUIRemote.Button.up, .down] where !isFocused(item) { press(direction, wait: 0.5) }
        press(.select, wait: 3)
    }
}

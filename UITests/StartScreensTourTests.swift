// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import XCTest

/// A tour of the search start screen, album cards, the editor's filters and Settings › Sharing & family (SPEC §7.7,
/// §17.4, §20.4), on iPhone and iPad, at the standard and at an accessibility text size.
///
/// Same requirements as `SmokeTests` (`PHOTOS_UITEST_LOGIN`); it only looks and navigates (a chosen filter is
/// cancelled). `PHOTOS_UITEST_ALBUM` names an album of the server whose card starts a search. With
/// `PHOTOS_UITEST_SHOTS=<folder>` it writes a screenshot of every step there.
@MainActor
final class StartScreensTourTests: XCTestCase {
    static let wait: TimeInterval = 60
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = true
        let environment = ProcessInfo.processInfo.environment
        guard let login = environment["PHOTOS_UITEST_LOGIN"], !login.isEmpty else {
            throw XCTSkip("Set PHOTOS_UITEST_LOGIN to a login link of a test server to run the UI tests.")
        }
        #if !os(iOS)
            throw XCTSkip("The tour is written for iPhone and iPad.")
        #endif
        try XCTSkipIf(
            (Bundle.main.bundleIdentifier ?? "").hasPrefix(SmokeTests.officialBundleId + ".uitests"),
            "Build the UI tests with a bundle id of your own (PHOTOS_BUNDLE_ID).")
        app = XCUIApplication()
        app.launchEnvironment["PHOTOS_DEBUG_LOGIN"] = login
        // Labels and faces of the cached previews, for the chips and portraits of the start screen.
        app.launchEnvironment["PHOTOS_DEBUG_LABEL_NOW"] = "1"
        app.launchEnvironment["PHOTOS_DEBUG_FACES_NOW"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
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

    func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    #if os(iOS)
        func launch(textSize: String? = nil) {
            if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
            app.launch()
            XCTAssertTrue(app.collectionViews.cells.firstMatch.waitForExistence(timeout: Self.wait), "No photo in the Library")
            pause(3)
        }

        func open(tab name: String) {
            let tab = app.tabButton(name)
            if tab.exists { tab.tap() } else { app.buttons[name].firstMatch.tap() }
            pause(2)
        }

        /// The start screen offers what the library has; a tap on an album's card starts the search with it.
        func testSearchStartScreen() {
            launch()
            open(tab: "Search")
            pause(6)
            shot("looks-01-search-start")
            XCTAssertTrue(app.staticTexts["Find"].firstMatch.waitForExistence(timeout: 10), "No start screen")
            app.swipeUp(velocity: .slow)
            pause(1)
            shot("looks-02-search-start-more")
            app.swipeDown(velocity: .fast)
            pause(1)
            if let title = ProcessInfo.processInfo.environment["PHOTOS_UITEST_ALBUM"], !title.isEmpty {
                let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
                XCTAssertTrue(card.waitForExistence(timeout: 10), "No card for the album")
                card.tap()
                pause(3)
                shot("looks-03-search-album")
                XCTAssertTrue(app.collectionViews.cells.firstMatch.waitForExistence(timeout: 10), "The album's search is empty")
            } else {
                app.buttons.matching(NSPredicate(format: "label CONTAINS 'Videos'")).firstMatch.tap()
                pause(2)
            }
        }

        func testCollectionsAndAlbums() {
            launch()
            if UIDevice.current.userInterfaceIdiom == .pad {
                // In portrait the sidebar is closed.
                let toggle = app.buttons["Toggle sidebar"].firstMatch
                if !app.cells["All albums"].exists, toggle.exists { toggle.tap() }
                let row = app.cells["All albums"].firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 10), "No Albums in the sidebar")
                row.tap()
                pause(3)
                shot("looks-10-albums")
                return
            }
            open(tab: "Collections")
            pause(4)
            shot("looks-10-collections")
            for _ in 0..<3 { app.swipeUp() }
            pause(1)
            shot("looks-11-collections-utilities")
            for _ in 0..<4 { app.swipeDown() }
            app.buttons["Albums"].firstMatch.tap()
            pause(3)
            shot("looks-12-albums")
        }

        /// The filters are pictures of the photo; the chosen one is marked. Nothing is saved.
        func testEditorFilters() {
            launch()
            app.collectionViews.cells.element(boundBy: 0).tap()
            let edit = app.buttons["Edit"].firstMatch
            XCTAssertTrue(edit.waitForExistence(timeout: Self.wait), "The viewer has no Edit button")
            pause(2)
            edit.tap()
            pause(4)
            shot("looks-20-editor")
            let tool = app.buttons["Filters"].firstMatch
            XCTAssertTrue(tool.waitForExistence(timeout: 10), "No Filters tool")
            tool.tap()
            pause(4)
            let vivid = app.buttons["Vivid"].firstMatch
            XCTAssertTrue(vivid.waitForExistence(timeout: 10), "No Vivid filter")
            vivid.tap()
            pause(1)
            XCTAssertTrue(vivid.isSelected, "The chosen filter is not marked")
            shot("looks-21-editor-filters")
            app.buttons["Cancel"].firstMatch.tap()
        }

        func testSettingsSharingAndLogOut() {
            launch()
            app.openSettings()
            pause(1)
            shot("looks-30-settings")
            app.buttons["settings-page-library"].firstMatch.tap()
            pause(1)
            shot("looks-31-settings-library")
            app.navigationBars.buttons.firstMatch.tap()
            pause(1)
            app.buttons["settings-page-sharing"].firstMatch.tap()
            pause(3)
            XCTAssertTrue(app.staticTexts["Partner sharing"].firstMatch.waitForExistence(timeout: 10), "No partner sharing")
            shot("looks-32-settings-sharing")
            app.navigationBars.buttons.firstMatch.tap()
            pause(1)
            app.buttons["settings-page-accounts"].firstMatch.tap()
            pause(1)
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Log out'")).firstMatch.tap()
            pause(1)
            shot("looks-33-log-out")
            XCTAssertTrue(
                app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Log out of'")).firstMatch.waitForExistence(timeout: 5),
                "The confirmation does not name the account")
        }

        func testLargeText() {
            launch(textSize: "UICTContentSizeCategoryAccessibilityXL")
            open(tab: "Search")
            pause(5)
            shot("looks-40-large-search")
            app.swipeUp(velocity: .slow)
            pause(1)
            shot("looks-41-large-search-more")
            // The tab bar is small after scrolling down.
            app.swipeDown(velocity: .fast)
            pause(1)
            if UIDevice.current.userInterfaceIdiom == .phone {
                open(tab: "Collections")
                pause(3)
                shot("looks-42-large-collections")
            }
        }
    #endif
}

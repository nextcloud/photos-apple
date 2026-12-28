// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import XCTest

/// A tour of the grid's glass and motion on iPhone (SPEC §17.2): the Library edge to edge with its floating date pill,
/// selecting tiles, an album grid, and — on two photos the test uploads first, dated now, and removes at the end — the
/// heart burst, a delete with its undo. Same requirements as `SmokeTests` (`PHOTOS_UITEST_LOGIN`); screenshots are
/// attached and, with `PHOTOS_UITEST_SHOTS=<folder>`, also written there, prefixed with `PHOTOS_UITEST_SHOT_PREFIX`.
@MainActor
final class GridMotionTourTests: XCTestCase {
    static let wait: TimeInterval = 60
    var app: XCUIApplication!

    var prefix: String { ProcessInfo.processInfo.environment["PHOTOS_UITEST_SHOT_PREFIX"] ?? "grid" }
    var album: String { ProcessInfo.processInfo.environment["PHOTOS_UITEST_ALBUM"] ?? "Lisbon 2025" }

    override func setUp() async throws {
        continueAfterFailure = true
        let environment = ProcessInfo.processInfo.environment
        guard let login = environment["PHOTOS_UITEST_LOGIN"], !login.isEmpty else {
            throw XCTSkip("Set PHOTOS_UITEST_LOGIN to a login link of a test server to run the UI tests.")
        }
        #if !os(iOS)
            throw XCTSkip("The tour is written for iPhone.")
        #endif
        app = XCUIApplication()
        app.launchEnvironment["PHOTOS_DEBUG_LOGIN"] = login
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if environment["PHOTOS_UITEST_REDUCE_MOTION"] == "1" {
            app.launchArguments += ["-UIAccessibilityReduceMotionEnabled", "YES"]
        }
        if environment["PHOTOS_UITEST_REDUCE_TRANSPARENCY"] == "1" {
            app.launchArguments += ["-UIAccessibilityReduceTransparencyEnabled", "YES"]
        }
    }

    override func tearDown() async throws {
        app?.terminate()
        app = nil
    }

    func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "\(prefix)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["PHOTOS_UITEST_SHOTS"], !folder.isEmpty {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(prefix)-\(name).png"))
        }
    }

    func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    var tiles: XCUIElementQuery { app.collectionViews.cells }

    func waitForTimeline() {
        let library = app.tabButton("Library")
        _ = library.waitForExistence(timeout: 20)
        pause(2)
        if let link = URL(string: "nextcloudphotos://library") { app.open(link) }
        pause(1)
        if library.exists { library.tap() }
        XCTAssertTrue(app.buttons["Select"].firstMatch.waitForExistence(timeout: Self.wait), "The Library did not show")
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: Self.wait), "No photo appeared in the timeline")
        pause(3)
    }

    /// The Library at the top, scrolled (date pill, content under the bars) and scrolled back up.
    func testLibraryEdgeToEdge() {
        app.launch()
        waitForTimeline()
        shot("01-library-top")
        app.swipeUp(velocity: .slow)
        pause(1.5)
        shot("02-library-scrolled")
        for _ in 0..<3 { app.swipeUp(velocity: .fast) }
        pause(2)
        shot("03-library-scrolled-further")
        app.swipeDown(velocity: .slow)
        pause(0.4)
        shot("04-library-handover")
        pause(1.5)
    }

    /// The memory stories of the Collections tab go off screen and come back while they play, scrolled away and behind
    /// another tab: going on to the next story there once trapped in SwiftUI (`ResolvedScrollBehavior.updateTarget`); the
    /// stories wait while they are not seen (`memoryStoriesOnScreen`).
    func testStoriesWhileOffScreen() throws {
        #if os(iOS)
            try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone, "The Collections tab is the iPhone's.")
            app.launch()
            waitForTimeline()
            app.openCollections()
            for _ in 0..<2 {
                app.swipeUp(velocity: .fast)
                pause(12)
                XCTAssertEqual(app.state, .runningForeground, "The app stopped while the stories were scrolled away")
                app.swipeDown(velocity: .fast)
                pause(2)
                app.tabButton("Library").tap()
                pause(12)
                XCTAssertEqual(app.state, .runningForeground, "The app stopped while another tab was shown")
                app.openCollections()
                pause(6)
            }
            shot("06-stories-back")
        #endif
    }

    /// Selection mode: three tiles selected, then one deselected again.
    func testSelection() {
        app.launch()
        waitForTimeline()
        app.buttons["Select"].firstMatch.tap()
        pause(1)
        for index in [0, 1, 2] where index < tiles.count { tiles.element(boundBy: index).tap() }
        pause(0.15)
        shot("10-selection-springing")
        pause(1)
        shot("11-selection-three")
        tiles.element(boundBy: 1).tap()
        pause(1)
        shot("12-selection-two")
        // The context menu stays available in the selection mode (as in Photos).
        tiles.element(boundBy: 0).press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Info"].firstMatch.waitForExistence(timeout: 10) || app.buttons["More"].firstMatch.exists)
        shot("13-selection-menu")
    }

    /// The viewer zooms out of the tile and back into it (the grid now reaches under the bars: the tile's frame must
    /// still be found).
    func testZoomIntoViewerAndBack() {
        app.launch()
        waitForTimeline()
        app.swipeUp(velocity: .slow)
        pause(1.5)
        tiles.element(boundBy: 6).tap()
        pause(0.12)
        shot("40-viewer-opening")
        pause(2)
        shot("41-viewer-open")
        app.swipeDown(velocity: .fast)
        pause(0.15)
        shot("42-viewer-closing")
        pause(1.5)
        shot("43-back-in-grid")
    }

    #if os(iOS)
        /// Turning the device (on an iPad the sidebar comes and goes with it) keeps the Library where it was scrolled to, and
        /// at the newest photos when it was there.
        func testRotationKeepsThePlace() {
            app.launch()
            waitForTimeline()
            defer { XCUIDevice.shared.orientation = .portrait }
            // The photos on screen (the grid has cells above and below it as well).
            // One snapshot: asking each cell for its frame takes minutes on an iPad.
            func shown() -> Set<String> {
                let screen = app.windows.firstMatch.frame.insetBy(dx: 0, dy: 40)
                func labels(_ element: any XCUIElementSnapshot) -> [String] {
                    // Not the rows of the iPad's sidebar, which are cells too.
                    if element.elementType == .cell, element.label.hasPrefix("Photo") {
                        return screen.intersects(element.frame) ? [element.label] : []
                    }
                    return element.children.flatMap(labels)
                }
                return Set((try? app.snapshot()).map(labels) ?? [])
            }
            let newest = shown()
            XCTAssertFalse(newest.isEmpty)
            shot("50-newest")
            XCUIDevice.shared.orientation = .landscapeLeft
            pause(3)
            shot("51-newest-landscape")
            XCTAssertFalse(shown().isDisjoint(with: newest), "Turning left the newest photos")
            XCUIDevice.shared.orientation = .portrait
            pause(3)
            for _ in 0..<3 { app.collectionViews.firstMatch.swipeDown(velocity: .fast) }
            pause(2)
            let place = shown()
            XCTAssertTrue(place.isDisjoint(with: newest), "The library is too short for this test")
            shot("52-scrolled")
            XCUIDevice.shared.orientation = .landscapeLeft
            pause(3)
            shot("53-scrolled-landscape")
            XCTAssertFalse(shown().isDisjoint(with: place), "Turning lost the place")
        }
    #endif

    /// An album's grid: under the bars, with its cover's colour as a wash. It opens at its top, where its cover is, in
    /// either order: only the Library opens at the newest photos at the bottom (SPEC §17.2).
    func testAlbumGrid() {
        app.launch()
        waitForTimeline()
        app.open(URL(string: "nextcloudphotos://albums")!)
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", album)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), "No album \(album)")
        pause(2)
        card.tap()
        XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 30), "The album showed no photos")
        pause(3)
        shot("20-album-top")
        XCTAssertTrue(tiles.firstMatch.isHittable, "The album did not open at its top")
        app.swipeUp(velocity: .slow)
        pause(1.5)
        shot("21-album-scrolled")

        for order in ["Newest first", "Oldest first"] {
            let options = app.navigationBars.buttons.matching(NSPredicate(format: "label IN {'More', 'Options', 'Album options'}"))
                .firstMatch
            XCTAssertTrue(options.waitForExistence(timeout: 5), "No options menu")
            options.tap()
            let choice = app.buttons[order].firstMatch
            if !choice.waitForExistence(timeout: 2) { app.buttons["Order"].firstMatch.tap() }
            XCTAssertTrue(choice.waitForExistence(timeout: 5), "No \(order)")
            choice.tap()
            pause(2)
            app.navigationBars.buttons.element(boundBy: 0).tap()
            pause(1)
            card.tap()
            pause(3)
            shot("22-album-\(order.prefix(6).lowercased())")
            XCTAssertTrue(tiles.firstMatch.isHittable, "The album did not open at its top: \(order)")
        }
    }

    /// Favourite, delete and undo through the selection bar, on two photos the test uploads first (dated now, so they are
    /// the newest of the library and under "Today" whatever day it runs) into a folder of its own, removed at the end.
    func testActionFeedback() async throws {
        let login = ProcessInfo.processInfo.environment["PHOTOS_UITEST_LOGIN"] ?? ""
        let folder = "Photos/UI test actions \(UUID().uuidString.prefix(8))"
        let server = try XCTUnwrap(TestServer(login: login, folder: folder), "PHOTOS_UITEST_LOGIN is not a login link")
        addTeardownBlock { try? await server.removeFolder() }
        _ = try await server.uploadPhotos(2, prefix: "grid-action")
        app.launch()
        waitForTimeline()
        // Only on the test's own photos, never on anything else of the library: they are the newest, under "Today".
        XCTAssertTrue(app.staticTexts["Today"].firstMatch.waitForExistence(timeout: Self.wait), "The uploaded photos did not arrive")
        guard app.staticTexts["Today"].firstMatch.exists else { return }
        app.buttons["Select"].firstMatch.tap()
        pause(1)
        tiles.element(boundBy: 0).tap()
        pause(1)
        let favorite = app.buttons["Add to favorites"].firstMatch
        // A run that stopped half-way may have left the photo a favourite: start from "not a favourite".
        let leftOver = app.buttons["Remove from favorites"].firstMatch
        if !favorite.waitForExistence(timeout: 3), leftOver.exists {
            leftOver.tap()
            pause(2)
        }
        XCTAssertTrue(favorite.waitForExistence(timeout: 5), "No Add to favorites in the selection bar")
        favorite.tap()
        pause(0.3)
        shot("30-heart-burst")
        pause(2)
        let unfavorite = app.buttons["Remove from favorites"].firstMatch
        if unfavorite.waitForExistence(timeout: 5) { unfavorite.tap() }
        pause(2)
        // The first is still selected: the second as well.
        tiles.element(boundBy: 1).tap()
        pause(1)
        app.buttons["Delete"].firstMatch.tap()
        pause(1.5)
        // The confirmation's button: a "Delete" above the selection bar at the bottom (the popover hides the bar's own
        // button from accessibility while it is open).
        let barTop = app.frame.height * 0.8
        let confirm = app.buttons.matching(identifier: "Delete").allElementsBoundByIndex.filter { $0.frame.maxY < barTop }
        XCTAssertFalse(confirm.isEmpty, "No confirmation")
        confirm.min { $0.frame.minY < $1.frame.minY }?.tap()
        pause(0.35)
        shot("31-delete-collapsing")
        pause(2)
        shot("32-deleted")
        let undo = app.buttons["Undo"].firstMatch
        if undo.waitForExistence(timeout: 8) {
            undo.tap()
            pause(8)
            shot("33-undone")
        }
    }
}

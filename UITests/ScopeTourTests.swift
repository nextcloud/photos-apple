// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import XCTest

/// A tour of "My Photos" and "All Photos" (SPEC §23) on iPhone and iPad.
///
/// Like `SmokeTests` it needs `PHOTOS_UITEST_LOGIN`, here of a user somebody shares a folder with photos with, who has
/// photos of their own in the timeline folder and a folder "Scans" with a photo outside of it. It leaves the account as
/// it was. With `PHOTOS_UITEST_SHOTS` set to a folder, it saves a screenshot of every step there.
@MainActor
final class ScopeTourTests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        guard let login = ProcessInfo.processInfo.environment["PHOTOS_UITEST_LOGIN"], !login.isEmpty else {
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

    func pause(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    /// The Library's title with this view in it: a button that opens the menu.
    func title(_ name: String) -> XCUIElement { app.navigationBars[name].firstMatch }

    /// Opens the menu at the title.
    func openTitleMenu(_ name: String) {
        XCTAssertTrue(title(name).waitForExistence(timeout: 20), "The title is not \(name): \(app.navigationBars.debugDescription)")
        let button = title(name).buttons[name].firstMatch
        XCTAssertTrue(button.exists, "The title is no menu: \(title(name).debugDescription)")
        button.tap()
        XCTAssertTrue(app.buttons["Choose My Photos folder…"].firstMatch.waitForExistence(timeout: 10), "No menu at the title")
    }

    func switchView(from: String, to: String) {
        openTitleMenu(from)
        // Not the title itself, which has the name of the view shown.
        app.buttons[to].firstMatch.tap()
        XCTAssertTrue(title(to).waitForExistence(timeout: 10), "The title does not say \(to)")
        pause(1)
    }

    func waitForTiles() {
        XCTAssertTrue(app.collectionViews.cells.firstMatch.waitForExistence(timeout: 60), "No photos in the timeline")
    }

    func setIncludesAll(_ on: Bool, shots: Bool) {
        app.openSettings(page: "sharing")
        let include = app.switches["Include all folders shared with me"].firstMatch
        XCTAssertTrue(include.waitForExistence(timeout: 10), "No switch for shared folders")
        pause(2)
        if (include.value as? String) != (on ? "1" : "0") { include.switches.firstMatch.tap() }
        pause(6)
        if shots { shot("02-settings") }
        // The page is pushed on the iPhone: Done is on the first screen.
        let done = app.buttons["settings-done"].firstMatch
        if !done.exists { app.navigationBars.buttons.firstMatch.tap() }
        XCTAssertTrue(done.waitForExistence(timeout: 5), "No Done on the first screen of Settings")
        done.tap()
        pause(1)
    }

    /// Picks a folder of the server where the folders of My Photos are listed.
    func chooseFolder(_ name: String) {
        app.buttons["Add folder…"].firstMatch.tap()
        let folder = app.buttons[name].firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout: 20), "No folder \(name) on the server")
        folder.tap()
        pause(2)
        app.buttons["Add This Folder"].firstMatch.tap()
        pause(4)
    }

    /// A folder without photos, and one that somebody deleted on the server: the Library says so instead of just being
    /// empty, and the way out is at hand.
    func testAFolderThatIsEmptyAndThenGone() async throws {
        let login = ProcessInfo.processInfo.environment["PHOTOS_UITEST_LOGIN"] ?? ""
        let server = try XCTUnwrap(TestServer(login: login, folder: "/Scope tour"))
        _ = try await server.uploadPhotos(0, prefix: "none")
        waitForTiles()
        app.openSettings(page: "sharing")
        XCTAssertTrue(app.buttons["Add folder…"].firstMatch.waitForExistence(timeout: 10), "No folders of My Photos in Settings")
        chooseFolder("Scope tour")
        let done = app.buttons["settings-done"].firstMatch
        if !done.exists { app.navigationBars.buttons.firstMatch.tap() }
        done.tap()
        pause(1)
        if title("All Photos").waitForExistence(timeout: 5) { switchView(from: "All Photos", to: "My Photos") }
        XCTAssertTrue(app.staticTexts["No photos in My Photos"].firstMatch.waitForExistence(timeout: 20), "The empty view does not say why")
        XCTAssertTrue(app.buttons["Show All Photos"].firstMatch.exists, "No way to all photos")
        shot("20-empty-folder")

        try await server.removeFolder()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["Folder not found"].firstMatch.waitForExistence(timeout: 60), "The gone folder is not named")
        shot("21-folder-gone")
        app.buttons["Choose folder…"].firstMatch.tap()
        XCTAssertTrue(
            app.staticTexts["Not on your Nextcloud any more"].firstMatch.waitForExistence(timeout: 10), "The folder is not marked")
        pause(1)
        shot("22-folder-gone-settings")
        app.buttons["Remove /Scope tour"].firstMatch.tap()
        pause(3)
        app.buttons["Done"].firstMatch.tap()
        waitForTiles()
        shot("23-everything-again")
    }

    func testMyPhotosAndAllPhotos() {
        waitForTiles()
        shot("01-library")
        setIncludesAll(true, shots: true)
        // An earlier run that failed may have left the other view.
        if title("My Photos").waitForExistence(timeout: 5) { switchView(from: "My Photos", to: "All Photos") }
        XCTAssertTrue(title("All Photos").waitForExistence(timeout: 20), "The Library does not say All Photos")
        shot("03-all-photos")
        openTitleMenu("All Photos")
        shot("04-title-menu")
        app.buttons["My Photos"].firstMatch.tap()
        XCTAssertTrue(title("My Photos").waitForExistence(timeout: 10))
        pause(1)
        shot("05-my-photos")

        // Somewhere in the past: the place in time stays.
        switchView(from: "My Photos", to: "All Photos")
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        pause(2)
        shot("06-past-all")
        switchView(from: "All Photos", to: "My Photos")
        shot("07-past-mine")

        // The same place in the months, and back.
        app.buttons["Months"].firstMatch.tap()
        pause(2)
        shot("07a-months-mine")
        switchView(from: "My Photos", to: "All Photos")
        shot("07b-months-all")
        switchView(from: "All Photos", to: "My Photos")

        // The next start shows the view chosen, from the first frame on.
        app.terminate()
        app.launch()
        XCTAssertTrue(title("My Photos").waitForExistence(timeout: 20), "The view is not remembered")
        waitForTiles()
        shot("08-next-start")

        // Only one folder, outside the timeline folders.
        openTitleMenu("My Photos")
        app.buttons["Choose My Photos folder…"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Add folder…"].firstMatch.waitForExistence(timeout: 10), "No choice of folders")
        pause(1)
        shot("09-folders")
        chooseFolder("Scans")
        shot("10-folder-chosen")
        app.buttons["Done"].firstMatch.tap()
        pause(2)
        shot("11-one-folder")
        XCTAssertLessThan(app.collectionViews.cells.count, 12, "Photos of other folders")

        openTitleMenu("My Photos")
        app.buttons["Choose My Photos folder…"].firstMatch.tap()
        let everything = app.buttons["Everything in my own storage"].firstMatch
        XCTAssertTrue(everything.waitForExistence(timeout: 10))
        everything.tap()
        pause(3)
        app.buttons["Done"].firstMatch.tap()
        pause(1)
        switchView(from: "My Photos", to: "All Photos")
        setIncludesAll(false, shots: false)
        XCTAssertTrue(title("Library").waitForExistence(timeout: 20), "Nothing differs any more, but the title says a view")
    }
}

// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import XCTest

extension XCUIApplication {
    /// The account button in the Library's top bar (SPEC §19.2).
    var accountMenu: XCUIElement { buttons["account-menu"].firstMatch }

    /// A tab of the bottom navigation: the native tab bar's button where the bar is shown (other tabs, iPad, while
    /// an activity runs), else the button of the Library's one bar of zoom levels and tabs (SPEC §17.5).
    @MainActor func tabButton(_ name: String) -> XCUIElement {
        let native = tabBars.buttons[name].firstMatch
        if native.exists { return native }
        return buttons.matching(identifier: "app-tab-\(name.lowercased())").firstMatch
    }

    /// The bottom bar on screen: the native tab bar, else the Library's one bar (`UnifiedLibraryBar`).
    @MainActor var bottomBar: XCUIElement {
        let native = tabBars.firstMatch
        if native.exists { return native }
        return otherElements["unified-library-bar"].firstMatch
    }

    /// Opens Settings, a sheet from the account button since there is no Settings tab (SPEC §19.2). Goes to the
    /// Library's root first (a tap on its tab), where the button is.
    @MainActor func openSettings(file: StaticString = #filePath, line: UInt = #line) {
        let library = tabButton("Library")
        if library.exists && library.isHittable { library.tap() }
        XCTAssertTrue(accountMenu.waitForExistence(timeout: 20), "No account button", file: file, line: line)
        accountMenu.tap()
        let settings = buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "No Settings in the account menu", file: file, line: line)
        // Until the menu has finished opening: a tap during its animation can miss the item.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        settings.tap()
        XCTAssertTrue(
            buttons["settings-done"].firstMatch.waitForExistence(timeout: 10), "Settings did not open", file: file, line: line)
    }

    /// Opens a page of Settings (SPEC §20.4): `accounts`, `library`, `sharing`, `notifications`, `backup`, `storage`, `privacy`,
    /// `advanced` or `about`.
    @MainActor func openSettings(page: String, file: StaticString = #filePath, line: UInt = #line) {
        openSettings(file: file, line: line)
        let row = buttons["settings-page-\(page)"].firstMatch
        for _ in 0..<4 where !(row.exists && row.isHittable) { swipeUp(velocity: .slow) }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "No Settings page \(page)", file: file, line: line)
        row.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
    }
}

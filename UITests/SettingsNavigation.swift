// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import XCTest

extension XCUIApplication {
    /// The account button in the Library's top bar (SPEC §19.2).
    var accountMenu: XCUIElement { buttons["account-menu"].firstMatch }

    /// A tab of the bottom navigation: the native tab bar's button where the bar is shown (other tabs, iPad, while
    /// an activity runs), else the button of the Library's floating bar (Collections and Search beside the zoom levels,
    /// SPEC §17.5; there is no Library in it).
    @MainActor func tabButton(_ name: String) -> XCUIElement {
        let native = tabBars.buttons.matching(.label(name)).firstMatch
        if native.exists { return native }
        return buttons.matching(identifier: "app-tab-\(name.lowercased())").firstMatch
    }

    /// The bottom bar on screen: the native tab bar, else the Library's one bar (`UnifiedLibraryBar`).
    @MainActor var bottomBar: XCUIElement {
        let native = tabBars.firstMatch
        if native.exists { return native }
        return otherElements["unified-library-bar"].firstMatch
    }

    /// The two bottom bars of the iPhone's Library, each when it can be seen and tapped. Never both (SPEC §17.5).
    @MainActor var bottomBarsShown: (tabs: Bool, levels: Bool) {
        let tab = tabBars.buttons["Library"].firstMatch
        let level = otherElements["unified-library-bar"].buttons["Years"].firstMatch
        return (tab.exists && tab.isHittable, level.exists && level.isHittable)
    }

    /// Looks at the bottom bars for a while and fails when both are there at once. Says which have been seen.
    @MainActor @discardableResult
    func watchBottomBars(
        _ seconds: TimeInterval, _ when: String, file: StaticString = #filePath, line: UInt = #line
    ) -> (tabs: Bool, levels: Bool) {
        var seen = (tabs: false, levels: false)
        let end = Date().addingTimeInterval(seconds)
        repeat {
            let now = bottomBarsShown
            XCTAssertFalse(now.tabs && now.levels, "Two bottom bars at once: \(when)", file: file, line: line)
            seen = (seen.tabs || now.tabs, seen.levels || now.levels)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        } while Date() < end
        return seen
    }

    /// The first element of `query` whose middle is on screen, clear of the bars: the years and months open at the newest
    /// cards, the oldest are above.
    @MainActor func onScreen(_ query: XCUIElementQuery) -> XCUIElement {
        _ = query.firstMatch.waitForExistence(timeout: 10)
        let clear = windows.firstMatch.frame.insetBy(dx: 0, dy: 130)
        return query.allElementsBoundByIndex.first { element in
            let frame = element.frame
            return clear.contains(CGPoint(x: frame.midX, y: frame.midY)) && element.isHittable
        } ?? query.firstMatch
    }

    /// Opens the More submenu of a photo's context menu, where the rare actions are.
    @MainActor func openMoreActions(file: StaticString = #filePath, line: UInt = #line) {
        let entries = buttons.matching(NSPredicate(format: "label == 'More'"))
        XCTAssertTrue(entries.firstMatch.waitForExistence(timeout: 10), "No More in the context menu", file: file, line: line)
        // While selecting, the selection bar under the menu has a More of its own.
        let more = entries.allElementsBoundByIndex.last { $0.isHittable } ?? entries.firstMatch
        more.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
    }

    /// The Collections tab, whose first shelf has the memories.
    @MainActor func openCollections(file: StaticString = #filePath, line: UInt = #line) {
        let tab = tabButton("Collections")
        XCTAssertTrue(tab.waitForExistence(timeout: 20), "No Collections tab", file: file, line: line)
        tab.tap()
        XCTAssertTrue(buttons["collections-add"].firstMatch.waitForExistence(timeout: 10), "No Collections", file: file, line: line)
    }

    /// Opens Settings, a sheet from the account button since there is no Settings tab (SPEC §19.2). Goes to the
    /// Library's root first (a tap on its tab), where the button is.
    @MainActor func openSettings(file: StaticString = #filePath, line: UInt = #line) {
        let library = tabButton("Library")
        if library.exists && library.isHittable { library.tap() }
        XCTAssertTrue(accountMenu.waitForExistence(timeout: 20), "No account button", file: file, line: line)
        accountMenu.tap()
        let settings = buttons.matching(.label("Settings")).firstMatch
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

extension NSPredicate {
    /// The German labels of what the tours that also run in German look for (docs/LOCALIZATION.md).
    private static let german = [
        "All": "Alle", "Close": "Schließen", "Collections": "Sammlungen", "Info": "Infos", "Library": "Mediathek", "Months": "Monate",
        "Open": "Öffnen", "Search": "Suche", "Settings": "Einstellungen",
    ]

    /// An element with this English label, or with its German one.
    static func label(_ english: String) -> NSPredicate {
        NSPredicate(format: "label IN %@", [english, german[english] ?? english])
    }
}

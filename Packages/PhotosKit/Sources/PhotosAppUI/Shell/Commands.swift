// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosDomain
import PhotosModel
import SwiftUI

/// Actions of the focused window, used by the menu bar (macOS) and keyboard shortcuts (iPadOS).
public struct MainActions {
    /// Destinations this account's server offers; the others are left out of the Go menu.
    var available: [AppDestination]
    var go: (AppDestination) -> Void
    var focusSearch: () -> Void
    /// Go ▸ Newest Photos: the bottom of the timeline shown, or of the Library.
    var showNewest: (() -> Void)? = nil
    var newAlbum: () -> Void
    var upload: () -> Void
    var openPublicLink: () -> Void
    var syncNow: () -> Void
    /// Import Library…: other services' exports (SPEC §15.7).
    var importLibrary: (() -> Void)? = nil
    /// Import from a camera, memory card or folder (Mac, iPad; SPEC §15.2).
    var importCard: (() -> Void)? = nil
    /// Edit ▸ Undo History… (SPEC §16.3.4).
    var showUndoHistory: (() -> Void)? = nil
    /// Opens the command palette (⌘K) for the focused grid or viewer (SPEC §16.2).
    var openPalette: ((GridActions?) -> Void)? = nil
    /// Opens an album, person, place, tag or photo of this window's account.
    var openLink: ((DeepLink) -> Void)? = nil
    /// Shows the search with these chips.
    var search: (([SearchFilter]) -> Void)? = nil
    /// View ▸ Edit Sidebar… (Mac; SPEC §19.1).
    var editSidebar: (() -> Void)? = nil
    /// View ▸ My Photos, All Photos (SPEC §23); nil while there is no difference between them.
    var scope: LibraryScope? = nil
    var showScope: ((LibraryScope) -> Void)? = nil
}

/// Actions of the focused photo grid or viewer, used by the menu bar.
public struct GridActions {
    var selectionCount: Int
    var allFavorite: Bool
    var toggleFavorite: () -> Void
    var delete: () -> Void
    var toggleInfo: () -> Void
    var addToAlbum: () -> Void
    var zoomIn: (() -> Void)?
    var zoomOut: (() -> Void)?
    /// Back to the whole photo (viewer only).
    var zoomToFit: (() -> Void)? = nil
    /// Opens the selected item in the viewer (grid only).
    var open: (() -> Void)? = nil
    /// Opens the photo editor for the selected photo.
    var edit: (() -> Void)? = nil
    var editDateAndLocation: (() -> Void)? = nil
    /// Saves the originals of the selection (to a folder on the Mac, to the photo library elsewhere).
    var export: (() -> Void)? = nil
    /// Originals of the selection for the system share sheet.
    var shareItems: [ShareableMedia] = []
    var shareTitle: String = ""
    /// Plays a slideshow of the selection, or of the grid or viewer's photos (SPEC VW-5).
    var slideshow: (() -> Void)? = nil
    /// Image ▸ Rotate Left/Right (`true`: right); nil when nothing selected can be rotated (read-only shares, videos…).
    var rotate: ((_ clockwise: Bool) -> Void)? = nil
    /// The albums the "Add to Album" submenu lists first.
    var recentAlbums: [Album] = []
    var addToRecentAlbum: ((Album) -> Void)? = nil
    /// "Add to Album ▸ New Album…" with the selection.
    var addToNewAlbum: (() -> Void)? = nil
    /// Image ▸ Use as Desktop Picture (Mac, one still photo; SPEC §15.4).
    var useAsDesktopPicture: (() -> Void)? = nil
    /// Image ▸ Flag / Rating with the selection (SPEC §15.2); nil when it cannot be rated.
    var cull: ((CullingCommand) -> Void)? = nil
    /// Image ▸ Flag ▸ Pick Best Shots with the selection (SPEC §21.4); nil when it cannot be rated.
    var pickBest: (() -> Void)? = nil
    /// Image ▸ Compare (2–4 selected).
    var compare: (() -> Void)? = nil
    /// Image ▸ Culling View: the loupe and filmstrip over the selection or the grid (SPEC §16.5.2).
    var loupe: (() -> Void)? = nil
    /// Image ▸ Delete Rejected… (the Library).
    var deleteRejected: (() -> Void)? = nil
    /// Image ▸ Edit With ▸ (Mac): the photo to open in another app.
    var editWith: EditWithTarget? = nil
}

/// An album opened in a window of its own (File ▸ Open in New Window, the album's context menu, ⌥-click; SPEC §6.2).
/// Codable: the window and its album are restored with the app.
public struct AlbumWindowValue: Codable, Hashable, Sendable {
    public var account: String
    public var albumId: String

    public init(account: String, albumId: String) {
        self.account = account
        self.albumId = albumId
    }

    /// The scene's id (`WindowGroup(id:for:)`).
    public static let sceneId = "album"
}

extension FocusedValues {
    @Entry public var mainActions: MainActions?
    @Entry public var gridActions: GridActions?
    /// The album the focused window shows (File ▸ Open in New Window).
    @Entry public var shownAlbum: AlbumWindowValue?
}

/// Wording that differs between the Mac (title case in menus, "Export…") and the other platforms.
enum PlatformWording {
    /// A menu or button title: title case on the Mac, sentence case elsewhere.
    static func title(mac: LocalizedStringResource, other: LocalizedStringResource) -> String {
        #if os(macOS)
            String(localized: mac)
        #else
            String(localized: other)
        #endif
    }
}

/// Menu bar commands (File, View, Image, Go) on the Mac; the same commands give iPadOS its keyboard shortcuts.
public struct PhotosCommands: Commands {
    @FocusedValue(\.mainActions) private var main
    @FocusedValue(\.gridActions) private var grid
    /// View ▸ Square Tiles: the same setting as Settings › On this device › Square tiles (`TileStyle`).
    @AppStorage(TileStyle.squareTilesKey) private var squareTiles = true
    @FocusedValue(\.shownAlbum) private var shownAlbum
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    public init() {}

    private var selectionCount: Int { grid?.selectionCount ?? 0 }

    public var body: some Commands {
        // After "New Window", which stays.
        CommandGroup(after: .newItem) {
            Button(String(localized: "New Album…", bundle: .module)) { main?.newAlbum() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(main == nil)
            Button(String(localized: "Open Public Album Link…", bundle: .module)) { main?.openPublicLink() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(main == nil)
            if supportsMultipleWindows {
                // The album the window shows, in a window of its own.
                Button(String(localized: "Open in New Window", bundle: .module)) {
                    if let shownAlbum { openWindow(id: AlbumWindowValue.sceneId, value: shownAlbum) }
                }
                .disabled(shownAlbum == nil)
            }
        }

        // Below Undo and Redo, which the system keeps.
        CommandGroup(after: .undoRedo) {
            Button(ChangeWording.historyMenuTitle) { main?.showUndoHistory?() }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(main?.showUndoHistory == nil)
        }

        CommandGroup(replacing: .importExport) {
            Button(String(localized: "Upload Photos…", bundle: .module)) { main?.upload() }
                // ⌘U: the toolbar has no upload button any more; this, drag and drop and Continuity Camera remain (SPEC §19.2).
                .keyboardShortcut("u")
                .disabled(main == nil)
            Button(
                String(
                    localized: "Import Library…", bundle: .module,
                    comment: "File menu item that opens the import of other services' exports (Google Photos, iCloud, Facebook…).")
            ) {
                main?.importLibrary?()
            }
            .disabled(main?.importLibrary == nil)
            // ⇧⌘I, as Import… in Photos.
            Button(CardImportAvailability.menuTitle) { main?.importCard?() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(main?.importCard == nil)
            Button(Self.exportTitle) { grid?.export?() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(grid?.export == nil || selectionCount == 0)
            if let grid, !grid.shareItems.isEmpty {
                ShareLink(items: grid.shareItems) { _ in
                    SharePreview(grid.shareTitle)
                } label: {
                    Text("Share…", bundle: .module)
                }
            } else {
                Button(String(localized: "Share…", bundle: .module)) {}.disabled(true)
            }
            Divider()
            Button(SlideshowRequest.menuTitle) { grid?.slideshow?() }
                .disabled(grid?.slideshow == nil)
        }

        CommandGroup(before: .sidebar) {
            ForEach([LibraryScope.mine, .all], id: \.self) { (scope: LibraryScope) in
                Toggle(
                    LibraryScopeWording.title(scope),
                    isOn: Binding(get: { main?.scope == scope }, set: { on in if on { main?.showScope?(scope) } })
                )
                // ⌥⌘1 and ⌥⌘2, beside the places of the Go menu (⌘1…⌘9).
                .keyboardShortcut(scope == .mine ? "1" : "2", modifiers: [.command, .option])
                .disabled(main?.scope == nil)
            }
            Divider()
            Button(String(localized: "Zoom In", bundle: .module)) { grid?.zoomIn?() }
                .keyboardShortcut("+")
                .disabled(grid?.zoomIn == nil)
            Button(String(localized: "Zoom Out", bundle: .module)) { grid?.zoomOut?() }
                .keyboardShortcut("-")
                .disabled(grid?.zoomOut == nil)
            Button(String(localized: "Zoom to Fit", bundle: .module)) { grid?.zoomToFit?() }
                .keyboardShortcut("0")
                .disabled(grid?.zoomToFit == nil)
            Toggle(String(localized: "Square Tiles", bundle: .module), isOn: $squareTiles)
                .keyboardShortcut("s", modifiers: [.command, .option])
            if main?.editSidebar != nil {
                Button(SidebarWording.editTitle) { main?.editSidebar?() }
            }
            Divider()
            // ⇧⌘R: ⌘R is Image ▸ Rotate Left, as in Photos.
            Button(String(localized: "Sync Now", bundle: .module)) { main?.syncNow() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(main == nil)
            Divider()
        }

        CommandMenu(String(localized: "Image", bundle: .module)) {
            // No key equivalents for Open and Edit: Return and Space open the selection in the grid itself.
            Button(String(localized: "Open", bundle: .module)) { grid?.open?() }
                .disabled(grid?.open == nil || selectionCount != 1)
            Button(String(localized: "Get Info", bundle: .module)) { grid?.toggleInfo() }
                .keyboardShortcut("i")
                .disabled(grid == nil)
            Divider()
            Button(String(localized: "Edit…", bundle: .module)) { grid?.edit?() }
                .disabled(grid?.edit == nil)
            Button(String(localized: "Edit Date and Location…", bundle: .module)) { grid?.editDateAndLocation?() }
                .disabled(grid?.editDateAndLocation == nil)
            // As in Photos: ⌘R turns to the left, ⌥⌘R to the right.
            Button(String(localized: "Rotate Left", bundle: .module)) { grid?.rotate?(false) }
                .keyboardShortcut("r")
                .disabled(grid?.rotate == nil)
            Button(String(localized: "Rotate Right", bundle: .module)) { grid?.rotate?(true) }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(grid?.rotate == nil)
            #if os(macOS)
                Button(DesktopPictureAction.title) { grid?.useAsDesktopPicture?() }
                    .disabled(grid?.useAsDesktopPicture == nil)
            #endif
            Divider()
            Button(
                grid?.allFavorite == true
                    ? String(localized: "Remove from Favorites", bundle: .module) : String(localized: "Add to Favorites", bundle: .module)
            ) { grid?.toggleFavorite() }
            .keyboardShortcut(".")
            .disabled(selectionCount == 0)
            Menu(String(localized: "Add to Album", bundle: .module, comment: "Submenu with the recent albums and New Album….")) {
                Button(String(localized: "New Album…", bundle: .module)) { grid?.addToNewAlbum?() }
                    .disabled(grid?.addToNewAlbum == nil)
                let albums: [Album] = grid?.recentAlbums ?? []
                if !albums.isEmpty {
                    Divider()
                    ForEach(albums) { album in
                        Button(album.title) { grid?.addToRecentAlbum?(album) }
                    }
                }
                Divider()
                Button(String(localized: "All Albums…", bundle: .module, comment: "Add to Album submenu: choose from every album.")) {
                    grid?.addToAlbum()
                }
                .keyboardShortcut("a", modifiers: [.command, .control])
            }
            .disabled(selectionCount == 0)
            CullingCommands(grid: grid)
            Divider()
            Button(String(localized: "Delete…", bundle: .module)) { grid?.delete() }
                .keyboardShortcut(.delete)
                .disabled(selectionCount == 0)
        }

        CommandMenu(String(localized: "Go", bundle: .module)) {
            let destinations: [AppDestination] = Self.goItems.filter { main?.available.contains($0) ?? true }
            ForEach(destinations) { destination in
                Button(String(localized: destination.title)) { main?.go(destination) }
                    .keyboardShortcut(Self.goShortcut(destination))
                    .disabled(main == nil)
            }
            Divider()
            // ⌥⌘↓ and not ⌘↓: that one moves to the end of a text field.
            Button(
                String(localized: "Newest Photos", bundle: .module, comment: "Go menu: scrolls the library to its newest photos.")
            ) { main?.showNewest?() }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(main?.showNewest == nil)
            Button(String(localized: "Search", bundle: .module)) { main?.focusSearch() }
                .keyboardShortcut("f")
                .disabled(main == nil)
            // Go to, search or do anything (SPEC §16.2).
            Button(PaletteWording.title) { main?.openPalette?(grid) }
                .keyboardShortcut("k")
                .disabled(main?.openPalette == nil)
        }
    }

    nonisolated static var exportTitle: String {
        PlatformWording.title(
            mac: LocalizedStringResource("Export…", bundle: .module), other: LocalizedStringResource("Save to Photos", bundle: .module))
    }

    /// Every place, also those that are no sidebar row any more (Photos, Videos, Map, Smart albums…: SPEC §19.1), grouped
    /// like the sidebar; destinations the server does not offer are filtered out.
    static let goItems: [AppDestination] = [
        .library, .photos, .videos, .favorites, .memories, .map, .albums, .sharedAlbums, .smartAlbums,
        .people, .places, .sharedWithYou,
        .folders, .tags, .archive, .recentlyDeleted, .cleanUp, .duplicates, .freeSpace, .insights, .stickers,
    ]

    /// ⌘1…⌘9 as before the slimmer sidebar, fixed per place (not by position, which moved with the server's features).
    static func goShortcut(_ destination: AppDestination) -> KeyEquivalent? {
        let numbered: [AppDestination] = [.library, .photos, .videos, .favorites, .memories, .map, .albums, .sharedAlbums, .smartAlbums]
        guard let index = numbered.firstIndex(of: destination) else { return nil }
        return KeyEquivalent(Character(String(index + 1)))
    }
}

extension View {
    /// `keyboardShortcut` that accepts nil.
    @ViewBuilder func keyboardShortcut(_ key: KeyEquivalent?) -> some View {
        if let key { keyboardShortcut(key) } else { self }
    }
}

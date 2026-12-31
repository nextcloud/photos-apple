// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosCore
import PhotosDomain
import PhotosModel
import PhotosStore
import SwiftUI

/// What something worked out from the library was made of: the account and the view (SPEC §23).
struct LibraryViewKey: Hashable {
    var account: AccountID
    var scope: LibraryScopeFilter
}

enum LibraryScopeWording {
    static func title(_ scope: LibraryScope) -> String {
        switch scope {
        case .mine:
            String(
                localized: "My Photos", bundle: .module,
                comment:
                    "One of the two views of the Library: the user's own photos, without folders shared with them. Title and menu item.")
        case .all:
            String(
                localized: "All Photos", bundle: .module,
                comment: "The other view of the Library: the user's own photos and the shared folders they want in it. Title and menu item."
            )
        }
    }

    /// The places that show the view chosen; the others (albums, people, tags, folders…) are the same in both.
    static let followers: Set<AppDestination> = [
        .library, .photos, .videos, .favorites, .memories, .onThisDay, .map, .places, .search, .collections,
    ]

    static func symbol(_ scope: LibraryScope) -> String {
        switch scope {
        case .mine: "person"
        case .all: "person.2"
        }
    }

    /// What the choice is called for VoiceOver and as a tooltip.
    static var menuTitle: String {
        PlatformWording.title(
            mac: LocalizedStringResource(
                "Photos Shown", bundle: .module, comment: "Mac toolbar menu: choose between My Photos and All Photos."),
            other: LocalizedStringResource("Photos shown", bundle: .module, comment: "Menu: choose between My Photos and All Photos."))
    }

    static var chooseFolderTitle: String {
        PlatformWording.title(
            mac: LocalizedStringResource(
                "Choose My Photos Folder…", bundle: .module,
                comment: "Menu item (Mac): choose the folders that make up the view My Photos."),
            other: LocalizedStringResource(
                "Choose My Photos folder…", bundle: .module, comment: "Menu item: choose the folders that make up the view My Photos."))
    }

    static var showAllTitle: String {
        String(localized: "Show All Photos", bundle: .module, comment: "Button and command: switches the Library to All Photos.")
    }

    static var showMineTitle: String {
        String(localized: "Show My Photos", bundle: .module, comment: "Command palette: switches the Library to My Photos.")
    }
}

/// The two views as a choice with a checkmark, and the way to the folders of "My Photos".
struct LibraryScopeMenuContent: View {
    let model: LibraryScopeModel
    let chooseFolders: () -> Void

    var body: some View {
        Picker(selection: Binding(get: { model.scope }, set: { model.scope = $0 })) {
            ForEach([LibraryScope.mine, .all], id: \.self) { (scope: LibraryScope) in
                Label(LibraryScopeWording.title(scope), systemImage: LibraryScopeWording.symbol(scope)).tag(scope)
            }
        } label: {
            Text(LibraryScopeWording.menuTitle)
        }
        .pickerStyle(.inline)
        .labelsHidden()
        Divider()
        Button(action: chooseFolders) {
            Label(LibraryScopeWording.chooseFolderTitle, systemImage: "folder")
        }
    }
}

/// The choice between "My Photos" and "All Photos" at the Library's title (SPEC §23): the title is a menu on iPhone, iPad
/// and Vision Pro; the Mac, whose window titles are no menus, has a small one beside it.
struct LibraryScopeTitleMenu: ViewModifier {
    @Environment(SessionModel.self) private var session
    /// The Library itself, and nothing is being selected.
    var isShown: Bool
    @Binding var choosesFolders: Bool

    var model: LibraryScopeModel? {
        guard isShown, let model = session.libraryScope, model.offersSwitch else { return nil }
        return model
    }

    func body(content: Content) -> some View {
        content
            .toolbar { menu }
            .sheet(isPresented: $choosesFolders) { MyPhotosFoldersSheet() }
    }

    @ToolbarContentBuilder var menu: some ToolbarContent {
        if let model {
            #if os(macOS)
                ToolbarItem(placement: .navigation) {
                    Menu {
                        LibraryScopeMenuContent(model: model) { choosesFolders = true }
                    } label: {
                        Label(LibraryScopeWording.menuTitle, systemImage: LibraryScopeWording.symbol(model.scope))
                    }
                    .help(LibraryScopeWording.menuTitle)
                    .accessibilityValue(LibraryScopeWording.title(model.scope))
                    .accessibilityIdentifier("library-scope")
                }
            #else
                ToolbarTitleMenu {
                    LibraryScopeMenuContent(model: model) { choosesFolders = true }
                }
            #endif
        }
    }
}

extension View {
    func libraryScopeTitleMenu(isShown: Bool, choosesFolders: Binding<Bool>) -> some View {
        modifier(LibraryScopeTitleMenu(isShown: isShown, choosesFolders: choosesFolders))
    }

    /// Says "My Photos" under the title of a place that follows the view, where the user may miss a photo of someone else.
    /// Vision Pro's windows have no subtitle.
    func libraryScopeSubtitle(_ session: SessionModel, isShown: Bool = true) -> some View {
        #if os(visionOS)
            return self
        #else
            let model: LibraryScopeModel? = session.libraryScope
            let shows: Bool = isShown && model?.offersSwitch == true && model?.scope == .mine
            return navigationSubtitle(shows ? LibraryScopeWording.title(.mine) : "")
        #endif
    }
}

/// Why "My Photos" has nothing to show, and what helps (SPEC §23).
struct EmptyMyPhotos {
    var title: String
    var message: String

    /// - Parameters:
    ///   - folders: the folders of "My Photos"; empty: everything on the user's own storage.
    ///   - missing: those of them the server did not have at the last sync.
    ///   - reading: the folders were just chosen, and one outside of the timeline folders is read for the first time.
    init(folders: [String], missing: [String], reading: Bool = false) {
        if !missing.isEmpty, missing.count == folders.count {
            title =
                missing.count == 1
                ? String(localized: "Folder not found", bundle: .module, comment: "Empty My Photos: its folder is gone from the server.")
                : String(localized: "Folders not found", bundle: .module, comment: "Empty My Photos: its folders are gone from the server.")
            message = Self.missingMessage(missing)
        } else {
            title =
                reading
                ? String(
                    localized: "Looking for photos…", bundle: .module,
                    comment: "Title of the empty view My Photos while its folders are read from the server for the first time.")
                : String(localized: "No photos in My Photos", bundle: .module, comment: "Title of the empty view My Photos.")
            message =
                folders.isEmpty
                ? String(
                    localized: "Photos and videos on your own storage appear here, without folders shared with you.", bundle: .module,
                    comment: "Below “No photos in My Photos”.")
                : String(
                    localized: "Photos and videos in \(folders.formatted(.list(type: .and))) appear here.", bundle: .module,
                    comment: "Below “No photos in My Photos”. The placeholder is one or more folders of the server.")
        }
    }

    static func missingMessage(_ missing: [String]) -> String {
        let folders: String = missing.formatted(.list(type: .and))
        return missing.count == 1
            ? String(
                localized: "\(folders) is not on your Nextcloud any more. It was renamed, moved or deleted.", bundle: .module,
                comment: "My Photos: its folder is gone from the server. The placeholder is the folder.")
            : String(
                localized: "\(folders) are not on your Nextcloud any more. They were renamed, moved or deleted.", bundle: .module,
                comment: "My Photos: its folders are gone from the server. The placeholder is the list of folders.")
    }
}

/// Keeps the Library where it is in time when the view is switched: the grid itself stays at the photo at its top, but
/// that one may not be in the other view.
@MainActor
final class LibraryScopePosition {
    private var top: (id: FileID, date: Date)?

    /// The view is switched; the model is still that of the old one. Nothing to do at the newest photos: the grid stays there.
    func leave(top id: FileID?, isAtNewest: Bool, model: GridModel) {
        top = isAtNewest ? nil : id.flatMap { id in model.row(id: id).map { (id, $0.timestamp) } }
    }

    /// The photo to go to in the new view: nil while nothing was left, or when the grid is at the right one already.
    func arrive(in model: GridModel) -> FileID? {
        guard let top, !model.isEmpty else { return nil }
        self.top = nil
        guard model.index(of: top.id) == nil else { return nil }
        return Self.nearest(to: top.date, in: model)
    }

    /// The photo closest in time in a lightweight or detailed model; items are in the grid's order, oldest first.
    nonisolated static func nearest(to date: Date, in model: GridModel) -> FileID? {
        let count = model.count
        guard count > 0 else { return nil }
        func timestamp(_ index: Int) -> Date { model.row(at: index)?.timestamp ?? .distantPast }
        var (low, high) = (0, count)
        while low < high {
            let middle = (low + high) / 2
            if timestamp(middle) < date { low = middle + 1 } else { high = middle }
        }
        let after = min(low, count - 1)
        let before = max(after - 1, 0)
        let isBeforeCloser = abs(timestamp(before).timeIntervalSince(date)) <= abs(timestamp(after).timeIntervalSince(date))
        return model.fileId(at: isBeforeCloser ? before : after)
    }

    /// The photo closest in time; `items` are in the grid's order, oldest first.
    nonisolated static func nearest(to date: Date, in items: [GridMedia]) -> FileID? {
        guard !items.isEmpty else { return nil }
        var (low, high) = (0, items.count)
        while low < high {
            let middle = (low + high) / 2
            if items[middle].timestamp < date { low = middle + 1 } else { high = middle }
        }
        let after = min(low, items.count - 1)
        let before = max(after - 1, 0)
        let isBeforeCloser =
            abs(items[before].timestamp.timeIntervalSince(date)) <= abs(items[after].timestamp.timeIntervalSince(date))
        return items[isBeforeCloser ? before : after].fileId
    }
}

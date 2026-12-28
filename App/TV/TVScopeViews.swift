// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosCore
import PhotosDomain
import SwiftUI

/// Chooses between "My Photos" and "All Photos" (SPEC §23) above the shelves and in the header of the library's and the
/// favourites' grid: a button with the name of the view that opens a menu. A menu, not a segmented control, because that
/// would change the view when the focus only passes over it. Nothing is shown while both views have the same photos.
struct TVScopeMenu: View {
    @Environment(SessionModel.self) private var session

    var body: some View {
        if let model = session.libraryScope, model.offersSwitch {
            Menu {
                TVScopePicker(model: model).pickerStyle(.inline).labelsHidden()
            } label: {
                Label {
                    TVText.title(of: model.scope)
                } icon: {
                    Image(systemName: TVText.symbol(of: model.scope))
                }
            }
            .accessibilityLabel(Text("Photos Shown", comment: "TV: VoiceOver label of the menu My Photos / All Photos."))
            .accessibilityValue(TVText.title(of: model.scope))
            .accessibilityIdentifier("tv-library-scope")
        }
    }
}

struct TVScopePicker: View {
    @Bindable var model: LibraryScopeModel

    var body: some View {
        Picker(selection: $model.scope) {
            ForEach(LibraryScope.allCases, id: \.self) { scope in
                TVText.title(of: scope).tag(scope)
            }
        } label: {
            Text("Photos Shown", comment: "TV settings: picker with the views My Photos and All Photos.")
        }
    }
}

/// The same choice in Settings, with what belongs to "My Photos". Its folders are chosen on another device: they come to
/// the TV with the synced settings (SPEC §22.5).
struct TVScopeSection: View {
    let model: LibraryScopeModel

    var body: some View {
        Section {
            TVScopePicker(model: model)
            LabeledContent {
                if folders.isEmpty {
                    Text("Everything in Your Own Storage", comment: "TV settings: what My Photos has when no folder was chosen.")
                } else {
                    Text(folders, format: .list(type: .and)).lineLimit(3)
                }
            } label: {
                TVText.title(of: .mine)
            }
        } header: {
            Text("Library", comment: "TV settings: section header of the choice between My Photos and All Photos.")
        } footer: {
            Text(
                "All Photos also has the photos of the folders shared with you that are in your library. Choose the folders in Nextcloud Photos on your iPhone, iPad or Mac.",
                comment: "TV settings: explanation under the choice between My Photos and All Photos.")
        }
    }

    /// The chosen folders without the slash in front; none when the top folder is chosen, which is everything.
    var folders: [String] {
        guard !model.personalFolders.contains("/") else { return [] }
        return model.personalFolders.map { String($0.dropFirst()) }
    }
}

extension TVText {
    static func title(of scope: LibraryScope) -> Text {
        switch scope {
        case .mine: Text("My Photos", comment: "TV: the view of the library with the user's own photos.")
        case .all: Text("All Photos", comment: "TV: the view of the library with own photos and those shared with the user.")
        }
    }

    static func symbol(of scope: LibraryScope) -> String {
        switch scope {
        case .mine: "person"
        case .all: "person.2"
        }
    }
}

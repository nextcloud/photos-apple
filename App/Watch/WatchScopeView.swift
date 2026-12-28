// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosModel
import SwiftUI

/// Which view of the library the watch's photos are from, and the wish for the other one (SPEC §23). The iPhone switches,
/// for itself and the watch; the tick stays at the view the photos on the watch are from until the new ones are here.
struct WatchScopeView: View {
    @Environment(WatchStore.self) private var store

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(WatchDigest.Scope.allCases, id: \.self) { scope in
                        Button {
                            store.show(scope)
                        } label: {
                            row(scope)
                        }
                        .accessibilityAddTraits(store.digest?.scope == scope ? .isSelected : [])
                    }
                } footer: {
                    footer
                }
            }
            .navigationTitle(Text("Photos Shown", comment: "Watch: the choice between My Photos and All Photos."))
        }
        .onDisappear { store.forgetFailedSwitch() }
    }

    func row(_ scope: WatchDigest.Scope) -> some View {
        HStack {
            Label {
                WatchText.title(of: scope)
            } icon: {
                Image(systemName: WatchText.symbol(of: scope))
            }
            Spacer(minLength: 0)
            if store.scopeSwitch == .asking(scope) || store.scopeSwitch == .waiting(scope) {
                ProgressView().frame(width: 20, height: 20)
            } else if store.digest?.scope == scope {
                Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
            }
        }
    }

    var footer: Text {
        switch store.scopeSwitch {
        case .waiting:
            Text(
                "Switched on your iPhone. The photos are on their way.",
                comment: "Watch: the iPhone shows the other view, its photos have not arrived.")
        case .unreachable:
            Text("Your iPhone didn't answer. The photos here stay as they are.", comment: "Watch: the view was not switched.")
        case .refused:
            Text(
                "Your iPhone didn't switch. Open Nextcloud Photos there first.",
                comment: "Watch: the iPhone refused to switch the view (locked, Guest Mode, logged out).")
        case .none, .asking:
            if store.isPhoneReachable {
                Text("This also changes the view on your iPhone.", comment: "Watch: explanation under My Photos / All Photos.")
            } else {
                Text(
                    "Your iPhone can't be reached. You can switch when it is nearby.",
                    comment: "Watch: explanation under My Photos / All Photos while the iPhone is not reachable.")
            }
        }
    }
}

/// "My Photos" has nothing for today: said so, with the way to the other view.
struct WatchEmptyScopeView: View {
    @Environment(WatchStore.self) private var store

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: WatchText.symbol(of: .mine)).font(.title2).foregroundStyle(.tint)
                Text("No photos in My Photos for today.", comment: "Watch: the view My Photos has neither memories nor favourites.")
                Button {
                    store.show(.all)
                } label: {
                    Text("Show All Photos", comment: "Watch: button that asks the iPhone for the view All Photos.")
                }
                .disabled(isAsking)
                if store.scopeSwitch != .none { WatchScopeView().footer }
            }
            .font(.footnote)
            .multilineTextAlignment(.center)
            .padding(.horizontal)
        }
    }

    var isAsking: Bool {
        switch store.scopeSwitch {
        case .asking, .waiting: true
        case .none, .unreachable, .refused: false
        }
    }
}

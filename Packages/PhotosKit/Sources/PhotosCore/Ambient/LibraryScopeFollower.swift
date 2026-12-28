// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation

#if canImport(WidgetKit)
    import WidgetKit
#endif

/// What shows the library outside the app's windows follows "My Photos" and "All Photos" (SPEC §23): the photo widgets are
/// loaded again and the photo of the day is chosen again when the view, or what belongs to it, has changed. The Apple Watch
/// has its own (`WatchBridge`), the Mac's desktop pictures follow with their next change.
@MainActor public final class LibraryScopeFollower {
    public static let shared = LibraryScopeFollower()

    /// Several changes in a row (a switch back and forth, a folder that was chosen and then read) count as one.
    var delay = Duration.seconds(1)
    /// Tests count these instead.
    var reloadWidgets: @MainActor () -> Void = LibraryScopeFollower.systemReload
    private var session: @MainActor () -> SessionModel? = { nil }
    private var observer: (any NSObjectProtocol)?
    private var pending: Task<Void, Never>?

    init() {}

    public func start(session: @escaping @MainActor () -> SessionModel?) {
        self.session = session
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: LibraryScopeModel.didChange, object: nil, queue: .main) {
            [weak self] note in
            let account = note.object as? String
            MainActor.assumeIsolated { self?.scopeChanged(account: account) }
        }
    }

    /// Only the account that is shown is outside the app.
    func scopeChanged(account: String?) {
        guard let session = session(), session.account.id.rawValue == account else { return }
        pending?.cancel()
        pending = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self else { return }
            self.reloadWidgets()
            await self.session()?.photoOfTheDaySettingsChanged()
        }
    }

    private static func systemReload() {
        #if canImport(WidgetKit) && !os(tvOS)
            for kind in AmbientKinds.photos { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
        #endif
    }
}

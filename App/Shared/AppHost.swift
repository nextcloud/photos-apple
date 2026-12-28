// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosCore

/// The one app model of the process.
///
/// It is created when the process starts (the app delegate asks for it in `didFinishLaunching`), not when a window appears:
/// a launch in the background — for a background task, a silent push, the "Back up now" intent or finished background
/// uploads — never shows a window, and would otherwise find no model to work with.
@MainActor enum AppHost {
    /// Asking for the model is what everything does that works with the app, also in the background: its databases may
    /// be closed there (`DatabaseSuspension`) and are opened again.
    static var model: AppModel {
        DatabaseSuspension.shared.wake()
        return shared
    }

    /// Only looks at the backup when the app leaves the screen: that is no reason to keep the databases open.
    static var backupWhenLeaving: BackupModel { shared.backup }

    private static let shared = AppModel()
}

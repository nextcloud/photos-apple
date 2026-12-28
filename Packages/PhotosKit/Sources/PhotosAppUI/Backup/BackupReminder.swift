// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosBackup
import PhotosCore
import SwiftUI

// Backup is off (SPEC §7.18.1): the account menu says so in a line, and the Library shows a small notice that can be
// closed for good. The notice is placed at the newest photos, where the Library opens; what stands above the oldest photo
// is never seen.

/// When the notice shows (testable without a view).
enum BackupReminder {
    /// `UserDefaults` key: the notice was closed on this device.
    static let dismissedKey = "backup.reminderDismissed"

    /// Backup could be on and is not: available here, and not left to the Files app.
    static func isOffered(isAvailable: Bool, settings: BackupSettings) -> Bool {
        isAvailable && !settings.isEnabled && settings.filesAppMode != .keepFiles
    }

    /// The notice follows the rules of the tips it stands in for: not on the first launch (`TipPlan`), not with
    /// Settings › Show Tips off, and never again once it was closed.
    static func isDue(isOffered: Bool, showsTips: Bool, launches: Int, isDismissed: Bool) -> Bool {
        isOffered && showsTips && !isDismissed && launches >= TipPlan.fromLaunch(.backup)
    }

    /// UI tests sign in with `PHOTOS_DEBUG_LOGIN` and see no notice, like no tips; `PHOTOS_DEBUG_TIPS=show` shows it.
    static var debugOverride: Bool? {
        #if DEBUG
            let environment = ProcessInfo.processInfo.environment
            if environment["PHOTOS_DEBUG_TIPS"] == "show" { return true }
            if environment["PHOTOS_DEBUG_LOGIN"] != nil { return false }
        #endif
        return nil
    }

    static var title: String {
        String(
            localized: "Backup is off", bundle: .module,
            comment: "Account menu and a small notice in the Library: the photos of this device are not backed up.")
    }

    @MainActor static var message: String {
        switch DeviceWording.kind {
        case .iPhone:
            String(
                localized: "Photos on this iPhone aren't on your Nextcloud yet.", bundle: .module,
                comment: "Small notice in the Library while backup is off (iPhone).")
        case .iPad:
            String(
                localized: "Photos on this iPad aren't on your Nextcloud yet.", bundle: .module,
                comment: "Small notice in the Library while backup is off (iPad).")
        case .mac:
            String(
                localized: "This Mac's Photos library isn't on your Nextcloud yet.", bundle: .module,
                comment: "Small notice in the Library while backup is off (Mac).")
        }
    }

    static var action: String {
        String(localized: "Set Up…", bundle: .module, comment: "Button of the notice \"Backup is off\": opens the backup set-up.")
    }
}

/// "Backup is off" with a button to set it up and one to close it for good: one quiet line for the Library, to be placed
/// at the newest photos. When there is nothing to say (backup is on, not available, or it was closed), `otherwise` takes
/// its place, so that the Library never says two things at once.
struct BackupReminderNotice<Otherwise: View>: View {
    @ViewBuilder var otherwise: Otherwise
    @Environment(SessionModel.self) private var session
    @Environment(AppModel.self) private var app
    @AppStorage(BackupReminder.dismissedKey) private var isDismissed = false
    @AppStorage(AppTips.showsTipsKey) private var showsTips = true
    @AppStorage(AppTips.launchesKey) private var launches = 0
    #if os(macOS)
        @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        if isShown {
            // One line where it fits; with large text the button goes under the text.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    text
                    Spacer(minLength: 0)
                    setUp
                    close
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 12) {
                        text
                        Spacer(minLength: 0)
                        close
                    }
                    setUp
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("backup-reminder")
        } else {
            otherwise
        }
    }

    var isShown: Bool {
        let backup = session.backup
        let offered: Bool = BackupReminder.isOffered(isAvailable: backup.isAvailable, settings: backup.settings)
        if let override = BackupReminder.debugOverride { return offered && override && !isDismissed }
        return BackupReminder.isDue(isOffered: offered, showsTips: showsTips, launches: launches, isDismissed: isDismissed)
    }

    var text: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(BackupReminder.title).font(.subheadline.weight(.medium))
                Text(BackupReminder.message).font(.footnote).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "icloud.slash").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    var setUp: some View {
        Button(BackupReminder.action) {
            BackupSummaryNavigation.openBackup(app: app, openSettings: settingsOpener)
        }
        .buttonStyle(.borderless)
        .font(.subheadline)
        .accessibilityIdentifier("backup-reminder-set-up")
    }

    var close: some View {
        Button {
            isDismissed = true
        } label: {
            Label(
                String(localized: "Don't Show Again", bundle: .module, comment: "Closes the notice \"Backup is off\" for good."),
                systemImage: "xmark"
            )
            .labelStyle(.iconOnly)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("backup-reminder-close")
    }

    var settingsOpener: (() -> Void)? {
        #if os(macOS)
            { openSettings() }
        #else
            nil
        #endif
    }
}

/// "Backup is off" in the account menu, while backup could be on: opens the set-up.
struct BackupOffMenuButton: View {
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Label {
                Text(BackupReminder.title)
                Text(BackupReminder.message)
            } icon: {
                Image(systemName: "icloud.slash")
            }
        }
        .accessibilityIdentifier("backup-off")
    }
}

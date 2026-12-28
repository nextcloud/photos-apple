// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import SwiftUI
import TipKit

/// What the Library has to say in passing, each with a way to close it: "Backup is off" and the tip that is due (SPEC
/// §22.2). Under the newest photos, where the Library opens; above the grid on the Mac.
struct LibraryNotices: View {
    /// The tips, when one is due.
    var tips: TipGroup?

    var body: some View {
        VStack(spacing: 0) {
            LibraryBackupNotice()
            if let tips { LibraryTips(group: tips) }
        }
    }
}

/// The place of the "Backup is off" notice.
struct LibraryBackupNotice: View {
    var body: some View {
        // `BackupReminderNotice()` comes with the round 13 backup branch (fix/r13-backup); it goes here once both are
        // together, and takes no space while there is nothing to say.
        EmptyView()
    }
}

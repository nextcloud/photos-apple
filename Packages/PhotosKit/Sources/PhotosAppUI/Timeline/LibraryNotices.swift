// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import SwiftUI
import TipKit

/// What the Library has to say in passing, one thing at a time and with a way to close it: "Backup is off", or else the
/// tip that is due (SPEC §22.2). Under the newest photos, where the Library opens; above the grid on the Mac.
struct LibraryNotices: View {
    /// The tips, when one is due.
    var tips: TipGroup?

    var body: some View {
        BackupReminderNotice {
            if let tips { LibraryTips(group: tips) }
        }
    }
}

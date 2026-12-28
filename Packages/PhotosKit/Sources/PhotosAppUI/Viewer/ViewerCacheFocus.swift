// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosModel
import SwiftUI

extension MediaViewer {
    /// The photos on the pages next to the one shown (SPEC §18.2): their decodes stay in memory under memory pressure.
    var neighbourFileIds: [FileID] { pages.neighbours(of: current) }
}

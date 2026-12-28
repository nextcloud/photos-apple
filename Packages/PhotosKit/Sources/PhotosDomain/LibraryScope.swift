// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

/// Which photos the Library and everything built from it shows (SPEC §23).
public enum LibraryScope: String, Codable, Sendable, CaseIterable {
    /// "My Photos": the user's own photos.
    case mine
    /// "All Photos": the user's own photos and the ones of the folders shared with them that they want in the Library.
    case all
}

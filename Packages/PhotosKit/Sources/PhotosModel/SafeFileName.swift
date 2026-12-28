// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation

/// File names that come from a server.
public enum SafeFileName {
    /// One path component that is safe to append to a folder: the part behind the last slash, without control characters.
    ///
    /// The server names a file twice, in its address and as a property (`nc:file-name`), and nothing makes the property a
    /// plain name: `../../x.jpg` appended to the folder of an export would be written outside of it. Names Nextcloud
    /// itself allows are not changed.
    /// - Parameter fallback: used when nothing usable is left (empty, `.` or `..`).
    public static func component(_ name: String, fallback: String = "photo") -> String {
        let last = name.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? ""
        let clean = String(String.UnicodeScalarView(last.unicodeScalars.filter { $0.properties.generalCategory != .control }))
        return clean.isEmpty || clean == "." || clean == ".." ? fallback : clean
    }
}

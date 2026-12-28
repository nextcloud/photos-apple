// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import PhotosStore

/// What the apps say when an account's database cannot be used, and after it was replaced (SPEC §5.4.2).
extension DatabaseProblem {
    public static var title: String {
        String(
            localized: "Your library can’t be opened", bundle: .module,
            comment: "Title of the screen shown instead of the library when the app's database on this device cannot be opened.")
    }

    public var explanation: String {
        switch self {
        case .diskFull:
            String(
                localized:
                    "This device is out of storage. Free up some space, then try again. Your photos on the server are not affected.",
                bundle: .module, comment: "Why the library cannot be opened: the device's storage is full.")
        case .unavailable:
            String(
                localized: "The library on this device can’t be reached right now. Your photos on the server are not affected.",
                bundle: .module, comment: "Why the library cannot be opened: its file is locked or in use at the moment.")
        case .damaged, .other:
            String(
                localized:
                    "The library on this device could not be read. If trying again doesn’t help, rebuild it: it is loaded from the server again. Changes that were not uploaded yet and the record of backed up photos are kept as far as possible. Your photos on the server are not affected.",
                bundle: .module,
                comment: "Why the library cannot be opened: its database is damaged. The buttons are Try Again and Rebuild Library.")
        }
    }

    /// Rebuilding helps: the file itself is what is wrong.
    public var offersRebuild: Bool {
        switch self {
        case .diskFull, .unavailable: false
        case .damaged, .other: true
        }
    }

    public static var tryAgainLabel: String {
        String(localized: "Try Again", bundle: .module, comment: "Button on the screen that says the library cannot be opened.")
    }

    public static var rebuildLabel: String {
        String(
            localized: "Rebuild Library", bundle: .module,
            comment: "Button on the screen that says the library cannot be opened: starts a new local database.")
    }
}

extension DatabaseRecovery.Outcome {
    public static var title: String {
        String(
            localized: "Your library is being rebuilt", bundle: .module,
            comment: "Title of the alert after the app's damaged database on this device was replaced.")
    }

    public var explanation: String {
        var sentences: [String] = [
            String(
                localized:
                    "The library on this device was damaged. It is loaded from the server again, where your photos are not affected.",
                bundle: .module, comment: "Alert after the damaged local database was replaced, first sentences.")
        ]
        if changes > 0 {
            sentences.append(
                String(
                    localized: "\(changes) changes that wait for the server were kept.", bundle: .module,
                    comment: "Alert after the damaged local database was replaced: edits not uploaded yet. Plural variations."))
        }
        if !isComplete {
            sentences.append(
                String(
                    localized:
                        "Some of what only this device knew could not be read, such as recent changes or which photos are backed up. The backup compares your photos with the server again.",
                    bundle: .module, comment: "Alert after the damaged local database was replaced: part of it was lost."))
        }
        sentences.append(
            String(
                localized: "The damaged file is kept on this device until you remove the account.", bundle: .module,
                comment: "Alert after the damaged local database was replaced, last sentence."))
        return sentences.joined(separator: " ")
    }
}

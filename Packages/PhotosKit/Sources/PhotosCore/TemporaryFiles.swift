// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import PhotosModel

/// The files the app writes into the temporary directory (SPEC §8): originals and pictures made from them, on their way to
/// another app, an upload or the screen. Most cannot be removed when they are used (the receiving app reads them whenever
/// it likes), and the system empties the directory when it likes, on the Mac hardly ever. So they are removed with their
/// account, and what is left is removed at the next launch.
public enum TemporaryFiles {
    /// Folders with photos of an account.
    public enum Folder: String, CaseIterable, Sendable {
        case export = "Export"
        case share = "Share"
        case shortcuts = "Shortcuts"
        case editWith = "EditWith"
        case clipboard = "Clipboard"
        case edits = "Edits"
        case liveEffects = "LiveEffects"
        case films = "MemoryFilms"
        case filmCopies = "MemoryFilmCopies"
        case creations = "Creations"
        case batchFixes = "BatchFix"
        case postcards = "Postcards"
        case yearInReview = "YearInReview"
        case thenAndNow = "then-and-now"
        case photoOfTheDay = "PhotoOfTheDay"
    }

    /// Folders of work that ends with the app (uploads that were being prepared, imports, downloads). They are only removed
    /// at launch: another account may be using them when one is removed. Not here: `Backup`, whose kept exports the next
    /// backup pass goes on with (`BackupEngine.sweepExports`).
    static let workFolders = ["Uploads", "ImportScratch", "Downloads"]
    static let workPrefixes = ["Import-", "CardImport-", "DeviceShare-", "DeviceVideo-", "DeviceShared-", sweepPrefix]
    private static let sweepPrefix = "Sweep-"

    /// Whether the temporary directory belongs to this app alone: always, except for a Mac build without the sandbox, where
    /// other apps have their files there.
    static var isPrivate: Bool {
        #if os(macOS)
            ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
        #else
            true
        #endif
    }

    static var directory: URL { FileManager.default.temporaryDirectory }

    /// A new folder of its own below `folder`.
    public static func newFolder(_ folder: Folder) throws -> URL {
        let url = directory.appending(path: "\(folder.rawValue)/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Where the photos handed to another app for editing are ("Edit With"), by account: the user may still be working on
    /// those of the other accounts when one is removed.
    public static func editWithFolder(_ id: AccountID) -> URL {
        directory.appending(path: "\(Folder.editWith.rawValue)/\(id.storageKey)", directoryHint: .isDirectory)
    }

    /// Removes what an account that is being removed left here. The other folders do not say whose photo is in them, and
    /// their files are made again when needed, so all of it goes.
    static func removeFiles(of id: AccountID, in directory: URL = directory) {
        let manager = FileManager.default
        for folder in Folder.allCases where folder != .editWith {
            try? manager.removeItem(at: directory.appending(path: folder.rawValue))
        }
        try? manager.removeItem(at: directory.appending(path: "\(Folder.editWith.rawValue)/\(id.storageKey)"))
    }

    /// Whether an entry of the temporary directory was written by an earlier run of the app: the folders above, and the
    /// names earlier versions used for single files (a UUID, `panorama-<id>.heic`, `<id>-<etag>.mp4`).
    static func isLeftover(_ name: String) -> Bool {
        if Folder(rawValue: name) != nil || workFolders.contains(name) || UUID(uuidString: name) != nil { return true }
        if workPrefixes.contains(where: name.hasPrefix) { return true }
        if name.hasPrefix("panorama-"), name.hasSuffix(".heic") { return true }
        return name.hasSuffix(".mp4") && name.prefix { $0 != "-" }.allSatisfy(\.isNumber) && name.contains("-")
    }

    /// Removes what earlier runs left, at launch, before anything new is written: the entries are only renamed here, which
    /// is quick, and deleted in the background.
    @discardableResult
    static func sweep(_ directory: URL = directory) -> Task<Void, Never>? {
        let manager = FileManager.default
        let names = ((try? manager.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []).filter(isLeftover)
        guard !names.isEmpty else { return nil }
        let bin = directory.appending(path: sweepPrefix + UUID().uuidString, directoryHint: .isDirectory)
        guard (try? manager.createDirectory(at: bin, withIntermediateDirectories: true)) != nil else { return nil }
        for name in names { try? manager.moveItem(at: directory.appending(path: name), to: bin.appending(path: name)) }
        return Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: bin) }
    }
}

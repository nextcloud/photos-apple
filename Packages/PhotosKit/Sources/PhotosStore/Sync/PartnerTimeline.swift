// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Synchronization

/// A folder someone shared with the user whose photos appear in the user's timeline ("partner sharing", SPEC SH-8).
///
/// Built from Nextcloud's normal sharing only: the partner shares a folder, and this app adds the received folder to the
/// folders it indexes. Nothing changes on the server, not even the Photos app's timeline folders, so the web app and
/// other devices are not affected.
public struct PartnerFolder: Codable, Hashable, Sendable, Identifiable {
    public var id: String { path }
    /// Where the received share is in the user's files (`/Anna's photos`).
    public var path: String
    public var ownerId: String
    public var ownerDisplayName: String

    public init(path: String, ownerId: String, ownerDisplayName: String) {
        self.path = path
        self.ownerId = ownerId
        self.ownerDisplayName = ownerDisplayName
    }
}

/// The folders shared with the user that are in their Library. Kept in the account's database, so it goes with the
/// account (logout, removal, wipe).
public struct PartnerSettings: Codable, Hashable, Sendable {
    /// The folders the user picked.
    public var folders: [PartnerFolder] = []
    /// The folders "Include all folders shared with me" found (`LibraryScopeSettings.includesAllShared`); empty while it is
    /// off. Apart from the picked ones, which are what is left when it is turned off.
    public var received: [PartnerFolder] = []
    /// Before "My Photos" and "All Photos" (SPEC §23), off hid the folders in the timeline. Only read to choose the view
    /// an account starts with (`LibraryScopeSettings.load`).
    public var showInTimeline = true

    public init(folders: [PartnerFolder] = [], received: [PartnerFolder] = [], showInTimeline: Bool = true) {
        self.folders = folders
        self.received = received
        self.showInTimeline = showInTimeline
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        folders = try container.decodeIfPresent([PartnerFolder].self, forKey: .folders) ?? []
        received = try container.decodeIfPresent([PartnerFolder].self, forKey: .received) ?? []
        showInTimeline = try container.decodeIfPresent(Bool.self, forKey: .showInTimeline) ?? true
    }

    /// Every folder that is in the Library, each once.
    public var included: [PartnerFolder] {
        let found = Set(received.map(\.path))
        return received + folders.filter { !found.contains($0.path) }
    }

    static let key = "partner.settings"

    public static func load(_ database: AccountDatabase) -> PartnerSettings {
        (try? database.writer.read { db in load(db) }) ?? PartnerSettings()
    }

    static func load(_ db: Database) -> PartnerSettings {
        AccountDatabase.setting(key, as: PartnerSettings.self, db: db) ?? PartnerSettings()
    }

    /// Changes some of the settings and keeps the others as they are stored.
    static func update(_ db: Database, _ change: (inout PartnerSettings) -> Void) throws {
        var settings = load(db)
        change(&settings)
        try AccountDatabase.setSetting(settings, for: key, db: db)
    }

    public func save(_ database: AccountDatabase) throws {
        try database.writer.write { db in try AccountDatabase.setSetting(self, for: Self.key, db: db) }
    }

    /// The partner folder that holds a file or folder path.
    public func partner(containing path: String) -> PartnerFolder? {
        included.first { PartnerPaths.isBelow(path, $0.path) }
    }
}

/// The partner folders of an account, readable from any thread: the grid asks it for every tile it badges.
public final class PartnerPaths: Sendable {
    private let paths = Mutex<[String]>([])

    public init() {}

    public func set(_ folders: [String]) { paths.withLock { $0 = folders } }

    /// Whether a directory (`GridMedia.directory`) is a partner folder or below one.
    public func contains(directory: String) -> Bool {
        paths.withLock { folders in folders.contains { Self.isBelow(directory, $0) } }
    }

    public var isEmpty: Bool { paths.withLock { $0.isEmpty } }

    /// `path` is `folder` itself or inside it.
    public static func isBelow(_ path: String, _ folder: String) -> Bool {
        if folder == "/" { return true }
        let trimmed = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        return path == trimmed || path.hasPrefix(trimmed + "/")
    }
}

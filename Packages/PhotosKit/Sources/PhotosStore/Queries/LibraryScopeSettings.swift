// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import PhotosDomain

/// What the user chose for "My Photos" and "All Photos" (SPEC §23). Kept in the account's database, so it goes with the
/// account (logout, removal, wipe). The folders and the switch for shared folders follow the user to their other devices
/// (SPEC §22.5); which view is shown stays on this one.
public struct LibraryScopeSettings: Codable, Hashable, Sendable {
    /// The view the Library shows on this device.
    public var selected: LibraryScope
    /// The folders of "My Photos" with their subfolders; empty: everything on the user's own storage.
    public private(set) var personalFolders: [String]
    /// "All Photos" has every folder shared with the user, also the ones shared later; off: the picked ones only
    /// (`PartnerSettings.folders`).
    public var includesAllShared: Bool

    public init(selected: LibraryScope = .all, personalFolders: [String] = [], includesAllShared: Bool = false) {
        self.selected = selected
        self.personalFolders = LibraryScopeFilter.normalized(personalFolders)
        self.includesAllShared = includesAllShared
    }

    static let key = "library.scope"

    /// Nothing stored yet: "All Photos", unless the user had hidden the folders shared with them from the timeline (the
    /// setting this replaces).
    public static func load(_ database: AccountDatabase) -> LibraryScopeSettings {
        (try? database.writer.read { db in load(db) }) ?? LibraryScopeSettings()
    }

    static func load(_ db: Database) -> LibraryScopeSettings {
        AccountDatabase.setting(key, as: LibraryScopeSettings.self, db: db)
            ?? LibraryScopeSettings(selected: PartnerSettings.load(db).showInTimeline ? .all : .mine)
    }

    public func save(_ database: AccountDatabase) throws {
        try database.writer.write { db in try AccountDatabase.setSetting(self, for: Self.key, db: db) }
    }

    /// Changes some of the settings and keeps the others as they are stored: the view, the folders and the switch are
    /// written by different parts of the app.
    static func update(_ db: Database, _ change: (inout LibraryScopeSettings) -> Void) throws {
        var settings = load(db)
        change(&settings)
        try AccountDatabase.setSetting(settings, for: key, db: db)
    }

    public static func update(
        _ database: AccountDatabase, _ change: @escaping @Sendable (inout LibraryScopeSettings) -> Void
    ) async throws {
        try await database.writer.write { db in try update(db, change) }
    }

    /// `update(_:_:)` after everything that is being written already, without making the caller wait for it.
    public static func update(
        _ database: AccountDatabase, _ change: @escaping @Sendable (inout LibraryScopeSettings) -> Void,
        completion: @escaping @Sendable ((any Error)?) -> Void
    ) {
        database.writer.asyncWrite { db in
            try update(db, change)
        } completion: { _, result in
            if case .failure(let error) = result { completion(error) } else { completion(nil) }
        }
    }

    public mutating func setPersonalFolders(_ folders: [String]) { personalFolders = LibraryScopeFilter.normalized(folders) }

    /// The filter of a view (default: the one the Library shows). "All Photos" is always `LibraryScopeFilter.all`, so
    /// that nothing is read again when only the folders of "My Photos" change.
    public func filter(for scope: LibraryScope? = nil, partnerFolders: [String]) -> LibraryScopeFilter {
        guard (scope ?? selected) == .mine else { return .all }
        return LibraryScopeFilter(scope: .mine, personalFolders: personalFolders, partnerFolders: partnerFolders)
    }
}

extension LibraryScopeFilter {
    /// The filter as the account's database has it, for code without a session (widgets, extensions).
    ///
    /// - Parameter scope: the view asked for; nil: the one the Library shows on this device.
    public static func load(_ database: AccountDatabase, scope: LibraryScope? = nil) -> LibraryScopeFilter {
        LibraryScopeSettings.load(database).filter(for: scope, partnerFolders: PartnerSettings.load(database).included.map(\.path))
    }

    /// Whether "My Photos" and "All Photos" can differ in this account: a personal folder is chosen, folders shared with
    /// the user are in the Library, or the index has photos that are not on the user's own storage.
    public static func viewsCanDiffer(_ database: AccountDatabase) -> Bool {
        guard LibraryScopeSettings.load(database).personalFolders.isEmpty, PartnerSettings.load(database).included.isEmpty else {
            return true
        }
        return hasMountedPhotos(database)
    }

    /// Whether the index has photos that are not on the user's own storage (one index lookup).
    public static func hasMountedPhotos(_ database: AccountDatabase) -> Bool {
        let sql = "SELECT EXISTS(SELECT 1 FROM media WHERE mountType <> '')"
        return (try? database.writer.read { db in try Bool.fetchOne(db, sql: sql) }) ?? false
    }

    /// The photos that are not on the user's own storage, so that "are there any" is one lookup.
    static func migrate(_ db: Database) throws {
        try db.execute(sql: "CREATE INDEX media_mounted ON media(mountType) WHERE mountType <> ''")
    }
}

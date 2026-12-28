// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import PhotosNetworking

/// The folders the index has besides the timeline folders: the ones shared with the user that they want in the Library
/// (SPEC SH-8) and the personal folders of "My Photos" (SPEC §23). Each is read and forgotten by itself; the library is
/// never read again for a change here.
extension SyncEngine {
    /// The additional folders that neither the timeline folders nor one another cover.
    func extraScopes(base: [String]) throws -> [String] {
        let wanted = try database.writer.read { db in
            PartnerSettings.load(db).included.map(\.path) + LibraryScopeSettings.load(db).personalFolders
        }
        var seen = Set<String>()
        // The top folder stands for the user's own storage in "My Photos"; it is not a reason to read everything.
        let folders = wanted.filter { $0 != "/" && seen.insert($0).inserted }
        return folders.filter { folder in !(base + folders).contains { $0 != folder && PartnerPaths.isBelow(folder, $0) } }
            .filter { !base.contains($0) }
    }

    /// Changes the partner folders the user picked. See `changeScopes(_:)`.
    public func setPartnerFolders(_ folders: [PartnerFolder]) async throws {
        try await changeScopes { db in try PartnerSettings.update(db) { $0.folders = folders } }
    }

    /// Changes the folders "Include all folders shared with me" found (none while it is off). See `changeScopes(_:)`.
    public func setReceivedFolders(_ folders: [PartnerFolder]) async throws {
        try await changeScopes { db in try PartnerSettings.update(db) { $0.received = folders } }
    }

    /// Changes the folders of "My Photos". See `changeScopes(_:)`.
    public func setPersonalFolders(_ folders: [String]) async throws {
        try await changeScopes { db in try LibraryScopeSettings.update(db) { $0.setPersonalFolders(folders) } }
    }

    /// Stores a changed choice of folders and brings the index in line: the photos of a new folder are read at once
    /// (that folder only, not the whole library), those of a folder nothing covers any more leave the index.
    ///
    /// Folders that are covered already cost nothing: nothing is fetched or removed.
    private func changeScopes(_ store: @escaping @Sendable (Database) throws -> Void) async throws {
        // A sync under way works with the folders from before: its walk would take a new folder for deleted photos, or
        // bring the ones of a removed folder back. It goes on afterwards where it stopped.
        let interrupted = await pauseSync()
        defer { if interrupted { Task { await self.sync() } } }
        // Nothing waits between the pause and the stored choice: a sync that starts now sees the new folders.
        let base = baseScopes
        let (before, after) = try storeChoice(store, base: base)
        for removed in before where !after.contains(removed) {
            try removeIndexRows(below: removed, except: base + after)
            try database.setSyncValue(Key.rootETag(removed), nil)
        }
        for added in after where !before.contains(added) && !before.contains(where: { PartnerPaths.isBelow(added, $0) }) {
            try await indexFolder(added)
        }
        if after != before { try storeMissingFolders(try missingFolders().filter(isStillWanted)) }
    }

    private func storeChoice(_ store: (Database) throws -> Void, base: [String]) throws -> (before: [String], after: [String]) {
        let before = try extraScopes(base: base)
        try database.writer.write(store)
        return (before, try extraScopes(base: base))
    }

    private func isStillWanted(_ folder: String) -> Bool {
        PartnerSettings.load(database).included.contains { $0.path == folder }
            || LibraryScopeSettings.load(database).personalFolders.contains(folder)
    }

    /// Reads every media file below one folder into the index, by modification time (every file has one), and stores the
    /// folder's ETag so the next sync only looks at what changed there.
    func indexFolder(_ folder: String) async throws {
        let etag = try await api.folderETag(folder)
        var cursor: Double?
        while true {
            try Task.checkCancellation()
            let asked = try changeMark()
            let page = try await api.indexPage(
                sourceFolders: [folder], mimeTypes: mimeTypes, properties: indexProperties, order: .modified, before: cursor, limit: 2000)
            try upsertFromServer(page.items, askedAt: asked)
            guard let next = page.next else { break }
            cursor = next
        }
        try storeRootETags([Root(folder: folder, etag: etag)])
    }

    /// Takes the photos below a folder out of the index, except the ones other folders of the index have.
    func removeIndexRows(below folder: String, except kept: [String] = []) throws {
        try database.writer.write { db in
            var arguments: StatementArguments = []
            func below(_ folder: String) -> String {
                LibraryScopeFilter.below(folder, table: "media") { text in
                    arguments += [text]
                    return "?"
                }
            }
            var condition = below(folder)
            for other in kept where other != folder && PartnerPaths.isBelow(other, folder) { condition += " AND NOT " + below(other) }
            try db.execute(sql: "DELETE FROM media WHERE \(condition)", arguments: arguments)
        }
    }

    // MARK: Folders that are gone

    /// The chosen folders the server did not have at the last sync (deleted, renamed, or no longer shared).
    public nonisolated static func missingFolders(_ database: AccountDatabase) throws -> [String] {
        guard let json = try database.syncValue(Key.missingFolders) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    }

    func missingFolders() throws -> [String] { try Self.missingFolders(database) }

    private func storeMissingFolders(_ folders: [String]) throws {
        guard try missingFolders() != folders else { return }
        let json = String(decoding: try JSONEncoder().encode(folders), as: UTF8.self)
        try database.setSyncValue(Key.missingFolders, folders.isEmpty ? nil : json)
    }

    /// Forgets the photos of the chosen folders the server does not have, and returns these folders. `roots`: the folders of
    /// the index that exist.
    ///
    /// The photos leave the index at once: "not found" is a definite answer (a storage that is away for a while answers with
    /// an error), and a folder that is not asked for any more changes no ETag either. When it comes back it is a new folder.
    func forgetMissingFolders(roots: [Root]) throws -> [String] {
        let base = baseScopes
        let extra = try extraScopes(base: base)
        let found = Set(roots.map(\.folder))
        let missing = extra.filter { !found.contains($0) }
        for folder in missing where try hasIndexRows(below: folder) {
            try removeIndexRows(below: folder, except: base + extra.filter { $0 != folder })
            try database.setSyncValue(Key.rootETag(folder), nil)
        }
        return missing
    }

    /// Remembers which chosen folders are gone: `missing`, and the personal folders covered by another folder of the index.
    /// Those are not asked for by a sync, so they are looked up here, once the sync has left the index without a photo of
    /// theirs.
    func noteMissingFolders(_ missing: [String]) async throws {
        var missing = missing
        let extra = try extraScopes(base: baseScopes)
        for folder in LibraryScopeSettings.load(database).personalFolders where folder != "/" && !extra.contains(folder) {
            guard try !hasIndexRows(below: folder) else { continue }
            do { _ = try await api.folderETag(folder) } catch NetworkError.notFound { missing.append(folder) }
        }
        try storeMissingFolders(missing.sorted())
    }

    func hasIndexRows(below folder: String) throws -> Bool {
        try database.writer.read { db in
            try Bool.fetchOne(
                db, sql: "SELECT EXISTS(SELECT 1 FROM media WHERE path >= ? AND path < ?)", arguments: [folder + "/", folder + "0"])
                ?? false
        }
    }
}

extension SyncEngine.Key {
    /// The chosen folders the server does not have (JSON array).
    static let missingFolders = "scope.missingFolders"
}

// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import OSLog
import PhotosCore
import PhotosDomain
import PhotosModel
import PhotosStore
import SwiftUI
import TVServices

/// What the TV's home screen shows, read from the account's store after each sync (SPEC §15.3). The sync itself is the
/// session's, the same as on the other platforms.
@MainActor
@Observable
final class TVLibrary {
    let session: SessionModel
    private(set) var memories: [Memory] = []
    private(set) var albums: [Album] = []
    private(set) var sharedAlbums: [Album] = []
    private(set) var favorites: [MediaItem] = []
    private(set) var recent: [MediaItem] = []
    private(set) var hasLoaded = false
    /// The view the shelves are of; it follows the chosen one when its photos have been read.
    private(set) var shownScope = LibraryScope.all
    @ObservationIgnored private let logger = Logger(subsystem: "com.nextcloud.photos", category: "tv")

    /// Shelves show this many photos; the grid behind "Show All" has the rest.
    static let shelfLimit = 30

    init(session: SessionModel) {
        self.session = session
    }

    /// Reads the shelves again; also refreshes the albums from the server when they are older than a few minutes and the
    /// Top Shelf's memories. Memories, favourites and recent photos are those of "My Photos" or "All Photos", whichever is
    /// chosen (SPEC §23); albums are the same in both.
    func load() async {
        guard let services = session.services, let library = session.scopedLibrary else { return }
        let scope = session.libraryScope?.scope ?? .all
        let snapshot = try? await library.memories()
        let favorites = await items(.favorites, limit: Self.shelfLimit)
        let recent = await items(.all, limit: Self.shelfLimit)
        // The other view was chosen, or a sync finished: that load has the shelves, this one may have read only a part.
        guard !Task.isCancelled else { return }
        // All shelves at once: never the memories of one view above the photos of the other.
        withAnimation(hasLoaded ? .default : nil) {
            if let snapshot {
                memories = TVShelves.memories(onThisDay: snapshot.onThisDay, recap: snapshot.recap, trips: snapshot.trips)
            } else if scope != shownScope {
                memories = []
            }
            self.favorites = favorites
            self.recent = recent
            shownScope = scope
        }
        readAlbums()
        hasLoaded = true
        if await CompanionExport.exportTopShelf(memories, services: services) {
            TVTopShelfContentProvider.topShelfContentDidChange()
        }
        do {
            try await session.refreshAlbums()
            readAlbums()
        } catch {
            logger.error("tv: albums not refreshed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func readAlbums() {
        guard let collections = session.services?.collections else { return }
        let newest: (Album, Album) -> Bool = { lhs, rhs in
            (lhs.dateEnd ?? lhs.lastModified ?? .distantPast) > (rhs.dateEnd ?? rhs.lastModified ?? .distantPast)
        }
        albums = ((try? collections.albums(.own)) ?? []).filter { $0.itemCount > 0 }.sorted(by: newest)
        sharedAlbums = ((try? collections.albums(.shared)) ?? []).filter { $0.itemCount > 0 }.sorted(by: newest)
    }

    /// Full items of a filter in the chosen view, newest first.
    func items(_ filter: MediaFilter, limit: Int? = nil) async -> [MediaItem] {
        guard let library = session.scopedLibrary else { return [] }
        let rows = (try? await library.fetchGridItems(filter, excludedFolders: session.excludedFolders)) ?? []
        let ids = limit.map { Array(rows.prefix($0)) } ?? rows
        return await media(ids.map(\.fileId))
    }

    /// Full items of these ids, in this order.
    func media(_ ids: [FileID]) async -> [MediaItem] {
        guard let services = session.services, !ids.isEmpty else { return [] }
        let byId = (try? await services.library.fetchItems(ids)) ?? [:]
        return ids.compactMap { byId[$0] }.filter { !$0.isLivePhotoVideo }
    }

    /// The photos and videos of an album, fetched from the server when they were never or not recently loaded.
    func media(of album: Album) async -> [MediaItem] {
        guard let services = session.services else { return [] }
        let local = (try? await services.collections.albumMedia(albumId: album.id)) ?? []
        let fetchedAt = try? services.collections.albumContentFetchedAt(albumId: album.id)
        if local.isEmpty || fetchedAt == nil || Date().timeIntervalSince(fetchedAt ?? .distantPast) > 600 {
            try? await session.refreshAlbumContent(album)
            return (try? await services.collections.albumMedia(albumId: album.id)) ?? local
        }
        return local
    }

    func album(id: String) -> Album? {
        (albums + sharedAlbums).first { $0.id == id } ?? (try? session.services?.collections.album(id: id)) ?? nil
    }
}

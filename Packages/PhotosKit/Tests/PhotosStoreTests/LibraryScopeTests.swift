// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Testing

@testable import PhotosDomain
@testable import PhotosModel
@testable import PhotosStore

/// "My Photos" and "All Photos" (SPEC §23): the one rule, as SQL and for a single photo, and the settings behind it.
@Suite struct LibraryScopeTests {
    static func photo(_ id: FileID, _ path: String, mount: String = "", time: Double? = nil) -> MediaItem {
        MediaItem(
            fileId: id, path: path, name: (path as NSString).lastPathComponent, mimeType: "image/jpeg", kind: .image,
            modifiedAt: Date(timeIntervalSince1970: time ?? Double(id)), mountType: mount)
    }

    static func store(_ items: [MediaItem]) throws -> LibraryStore {
        let store = LibraryStore(database: try AccountDatabase.temporary())
        try store.upsert(items)
        return store
    }

    func ids(_ store: LibraryStore, _ filter: LibraryScopeFilter) throws -> [FileID] {
        try store.scoped(filter).gridItems(.all).map(\.fileId).sorted()
    }

    @Test func myPhotosAreTheOwnStorageWithoutSetUp() throws {
        let store = try Self.store([
            Self.photo(1, "/Photos/a.jpg"), Self.photo(2, "/Photos/Team/b.jpg", mount: "group"),
            Self.photo(3, "/Anna/c.jpg", mount: "shared"), Self.photo(4, "/Ben/d.jpg"),
        ])
        #expect(try ids(store, .all) == [1, 2, 3, 4])
        #expect(try ids(store, LibraryScopeFilter(scope: .mine)) == [1, 4])
        // A folder known as somebody else's is not the user's, also when the server did not say how it is mounted.
        #expect(try ids(store, LibraryScopeFilter(scope: .mine, partnerFolders: ["/Anna", "/Ben"])) == [1])
    }

    @Test func personalFoldersAreExactAboutNames() throws {
        let store = try Self.store([
            Self.photo(1, "/Ann/a.jpg"), Self.photo(2, "/Anna/b.jpg"), Self.photo(3, "/ann/c.jpg"), Self.photo(4, "/Ann/2025/d.jpg"),
            Self.photo(5, "/100%_real/e.jpg"), Self.photo(6, "/100x-real/f.jpg"), Self.photo(7, "/Ann"),
        ])
        #expect(try ids(store, LibraryScopeFilter(scope: .mine, personalFolders: ["/Ann"])) == [1, 4])
        #expect(try ids(store, LibraryScopeFilter(scope: .mine, personalFolders: ["/Ann/"])) == [1, 4])
        #expect(try ids(store, LibraryScopeFilter(scope: .mine, personalFolders: ["/100%_real"])) == [5])
        #expect(try ids(store, LibraryScopeFilter(scope: .mine, personalFolders: ["/ann", "/Anna"])) == [2, 3])
    }

    @Test func aSharedFolderInsideAPersonalOneIsTheUsersOnlyWhenChosen() throws {
        let store = try Self.store([
            Self.photo(1, "/Family/a.jpg"), Self.photo(2, "/Family/Anna/b.jpg", mount: "shared"), Self.photo(3, "/Photos/c.jpg"),
        ])
        let partners = ["/Family/Anna"]
        #expect(try ids(store, LibraryScopeFilter(scope: .mine, personalFolders: ["/Family"], partnerFolders: partners)) == [1])
        #expect(
            try ids(store, LibraryScopeFilter(scope: .mine, personalFolders: ["/Family", "/Family/Anna"], partnerFolders: partners)) == [
                1, 2,
            ])
        // The top folder: everything on the user's own storage.
        #expect(try ids(store, LibraryScopeFilter(scope: .mine, personalFolders: ["/"], partnerFolders: partners)) == [1, 3])
    }

    @Test func albumsPeopleTagsAndTheArchiveAreTheSameInBothViews() throws {
        var archived = Self.photo(2, "/.archive/b.jpg", mount: "shared")
        archived.isArchived = true
        let store = try Self.store([Self.photo(1, "/Anna/a.jpg", mount: "shared"), archived])
        let mine = store.scoped(LibraryScopeFilter(scope: .mine))
        #expect(try mine.gridItems(.fileIds([1])).map(\.fileId) == [1])
        #expect(try mine.gridItems(.archived).map(\.fileId) == [2])
        #expect(try mine.gridItems(.photos).isEmpty)
        #expect(try mine.gridItems(.favorites).isEmpty)
    }

    /// The SQL and `contains` are the same rule, whatever the folders are called and however they are nested.
    @Test func sqlAndContainsAgreeOnRandomPaths() throws {
        var random = RepeatableRandom(state: 47)
        let names = ["Ann", "Anna", "ann", "Ann ", "100%", "100_", "100x", "a%b", "Übung", "U\u{308}bung", "日本", "x0", "x.", "\\", "'"]
        func folder(_ depth: Int) -> String { "/" + (0..<depth).map { _ in names.randomElement(using: &random)! }.joined(separator: "/") }
        var paths = Set<String>()
        while paths.count < 600 { paths.insert(folder(Int.random(in: 1...4, using: &random)) + "/p.jpg") }
        let items = paths.sorted().enumerated().map { index, path in
            Self.photo(FileID(index + 1), path, mount: ["", "", "shared", "group", "external"].randomElement(using: &random)!)
        }
        let store = try Self.store(items)
        var matched = 0
        for _ in 0..<300 {
            let filter = LibraryScopeFilter(
                scope: Bool.random(using: &random) || Bool.random(using: &random) ? .mine : .all,
                personalFolders: (0..<Int.random(in: 0...3, using: &random)).map { _ in
                    Int.random(in: 0..<20, using: &random) == 0 ? "/" : folder(Int.random(in: 1...3, using: &random))
                },
                partnerFolders: (0..<Int.random(in: 0...4, using: &random)).map { _ in folder(Int.random(in: 1...3, using: &random)) })
            let expected = items.filter { filter.contains(path: $0.path, mountType: $0.mountType) }.map(\.fileId)
            #expect(try ids(store, filter) == expected, "\(filter)")
            matched += expected.count
        }
        #expect(matched > 1000, "the folders do match something")
    }

    @Test func photosOfThisDeviceAreInBothViews() {
        let filter = LibraryScopeFilter(scope: .mine, personalFolders: ["/Ann"])
        #expect(filter.contains(path: "/", mountType: "device"))
    }

    @Test func theOrderOfTheFoldersMakesNoDifference() {
        let one = LibraryScopeFilter(scope: .mine, personalFolders: ["/B", "/A/", "/A"])
        #expect(one == LibraryScopeFilter(scope: .mine, personalFolders: ["/A", "/B"]))
        #expect(one.personalFolders == ["/A", "/B"])
    }

    // MARK: What follows the view

    /// Memories, the map, search, places, favourites: each has only its own photos in "My Photos".
    @Test func everythingBuiltFromTheLibraryFollowsTheView() async throws {
        let calendar = Calendar.current
        let now = Date()
        let lastYear = calendar.date(byAdding: .year, value: -1, to: now)!
        func item(_ id: FileID, _ folder: String, mount: String, place: String, latitude: Double) -> MediaItem {
            MediaItem(
                fileId: id, path: "\(folder)/beach\(id).jpg", mimeType: "image/jpeg", modifiedAt: lastYear, capturedAt: lastYear,
                latitude: latitude, longitude: 11, place: place, isFavorite: true, mountType: mount)
        }
        let store = try Self.store([
            item(1, "/Photos", mount: "", place: "Munich", latitude: 48), item(2, "/Photos", mount: "", place: "Munich", latitude: 48),
            item(3, "/O'Brien", mount: "shared", place: "Oslo", latitude: 59.9),
            item(4, "/O'Brien", mount: "shared", place: "Munich", latitude: 48),
        ])
        // The folder's name has a quote: some queries have the condition written into them.
        let mine = store.scoped(LibraryScopeFilter(scope: .mine, partnerFolders: ["/O'Brien"]))
        let all = store.scoped(.all)

        #expect(try await mine.search(LibrarySearch(texts: ["beach"])).map(\.fileId).sorted() == [1, 2])
        #expect(try await all.search(LibrarySearch(texts: ["beach"])).count == 4)
        #expect(try await mine.placeNames() == ["Munich"])
        #expect(try await mine.mostPhotographedPlaces(limit: 5) == ["Munich"])
        #expect(try await all.placeNames() == ["Munich", "Oslo"])
        #expect(try await mine.years().map(\.count) == [2])

        let world = MapRegion(minLatitude: -90, maxLatitude: 90, minLongitude: -180, maxLongitude: 180)
        #expect(try await mine.mapCells(in: world, cellLatitude: 1, cellLongitude: 1).map(\.count) == [2])
        #expect(try await mine.mapItemCount(in: world) == 2)
        #expect(try await all.mapItemCount(in: world) == 4)
        #expect(try await mine.mapGridItems(in: world, limit: 10).map(\.fileId).sorted() == [1, 2])
        #expect(try #require(await mine.mapOverview()).region.maxLatitude < 50)
        #expect(try await mine.locatedItems().count == 2)

        #expect(try mine.onThisDayItems(now: now).map(\.fileId).sorted() == [1, 2])
        #expect(try mine.favoriteImages().map(\.fileId).sorted() == [1, 2])
        #expect(try mine.gridItems(.favorites).count == 2)
        let memories = try await mine.memories(now: now)
        #expect(Set(memories.onThisDay.flatMap(\.items)).isSubset(of: [1, 2]))
        let year = calendar.component(.year, from: lastYear)
        #expect(try await mine.yearReviewItems(year: year).count == 2)
        #expect(try await all.yearReviewItems(year: year).count == 4)

        // One photo is looked up whatever the view: an album or a link may ask for it.
        #expect(try mine.item(3) != nil)
        #expect(try await mine.fetchItems([3]).count == 1)
    }

    @Test func theServersPlacesAreCountedAnewInMyPhotos() async throws {
        func item(_ id: FileID, _ place: String?, mount: String, time: Double) -> MediaItem {
            MediaItem(
                fileId: id, path: "/P/\(id).jpg", mimeType: "image/jpeg", modifiedAt: Date(timeIntervalSince1970: time), place: place,
                mountType: mount)
        }
        let store = try Self.store([
            item(1, "Munich", mount: "", time: 10), item(2, "Munich", mount: "", time: 20), item(3, "Munich", mount: "shared", time: 30),
            item(4, "Oslo", mount: "shared", time: 40), item(5, "Rome", mount: "", time: 50), item(6, nil, mount: "", time: 60),
        ])
        let server = [
            Place(name: "Munich", countryCode: "DE", itemCount: 3, coverFileId: 3), Place(name: "Oslo", itemCount: 1, coverFileId: 4),
            Place(name: "Rome", itemCount: 1, coverFileId: 5),
        ]
        #expect(try await store.places(server) == server)
        let mine = store.scoped(LibraryScopeFilter(scope: .mine))
        #expect(
            try await mine.places(server) == [
                Place(name: "Munich", countryCode: "DE", itemCount: 2, coverFileId: 2), Place(name: "Rome", itemCount: 1, coverFileId: 5),
            ])
        #expect(try await mine.inView([1, 3, 4, 99]) == [1])
        #expect(try await store.inView([1, 99]) == [1, 99])
    }

    /// Within an album everything is found; without one, photos only known from albums are not "My Photos".
    @Test func aSearchWithinAnAlbumFindsAllOfIt() async throws {
        let store = try Self.store([Self.photo(1, "/Photos/a.jpg"), Self.photo(2, "/Anna/b.jpg", mount: "shared")])
        let collections = CollectionStore(database: store.database)
        try collections.replaceAlbums([Album(kind: .own, name: "x")], kind: .own)
        try await store.database.writer.write { db in
            for id in [1, 2] {
                try db.execute(
                    sql: "INSERT INTO albumItem (albumId, fileId, childName, position) VALUES ('own:x', ?, '', ?)", arguments: [id, id])
            }
        }
        let mine = store.scoped(LibraryScopeFilter(scope: .mine))
        #expect(try await mine.search(LibrarySearch(albumIds: ["own:x"])).map(\.fileId).sorted() == [1, 2])
        var photos = LibrarySearch()
        photos.photosOnly = true
        #expect(try await mine.search(photos).map(\.fileId) == [1])
    }

    // MARK: Settings

    @Test func hiddenPartnerPhotosBecomeMyPhotos() throws {
        let database = try AccountDatabase.temporary()
        #expect(LibraryScopeSettings.load(database) == LibraryScopeSettings())
        // What earlier versions stored: no `received`.
        let old = #"{"folders":[{"path":"/Anna","ownerId":"anna","ownerDisplayName":"Anna"}],"showInTimeline":false}"#
        try database.setSyncValue(PartnerSettings.key, old)
        #expect(PartnerSettings.load(database).folders.map(\.path) == ["/Anna"])
        #expect(LibraryScopeSettings.load(database).selected == .mine)
        #expect(LibraryScopeFilter.load(database) == LibraryScopeFilter(scope: .mine, partnerFolders: ["/Anna"]))
        #expect(LibraryScopeFilter.load(database, scope: .all) == .all)
        // Once chosen, the old setting has no say.
        try LibraryScopeSettings(selected: .all).save(database)
        #expect(LibraryScopeSettings.load(database).selected == .all)
    }

    @Test func settingsSurviveANewIndex() async throws {
        let database = try AccountDatabase.temporary()
        let settings = LibraryScopeSettings(selected: .mine, personalFolders: ["/Family", "/Me/"], includesAllShared: true)
        try settings.save(database)
        try LibraryStore(database: database).deleteIndex()
        #expect(LibraryScopeSettings.load(database) == settings)
        #expect(settings.personalFolders == ["/Family", "/Me"])
    }

    @Test func theViewsCanDifferOnlyWithPhotosFromElsewhereOrAFolder() throws {
        let store = try Self.store([Self.photo(1, "/Photos/a.jpg")])
        #expect(!LibraryScopeFilter.viewsCanDiffer(store.database))
        try store.upsert([Self.photo(2, "/Photos/Team/b.jpg", mount: "group")])
        #expect(LibraryScopeFilter.viewsCanDiffer(store.database))
        try store.delete([2])
        #expect(!LibraryScopeFilter.viewsCanDiffer(store.database))
        try LibraryScopeSettings(personalFolders: ["/Me"]).save(store.database)
        #expect(LibraryScopeFilter.viewsCanDiffer(store.database))
        let plan = try store.database.writer.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN SELECT EXISTS(SELECT 1 FROM media WHERE mountType <> '')")
                .map { (row: Row) -> String in row["detail"] }
        }
        #expect(plan.contains { $0.contains("media_mounted") }, "\(plan)")
    }
}

/// The same "random" paths in every run.
private struct RepeatableRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

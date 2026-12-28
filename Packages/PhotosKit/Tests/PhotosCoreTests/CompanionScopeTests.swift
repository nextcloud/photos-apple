// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import PhotosCore
@testable import PhotosDomain
@testable import PhotosModel
@testable import PhotosNetworking
@testable import PhotosStore

/// "My Photos" and "All Photos" outside the app's windows (SPEC §23): the Apple Watch, widgets, desktop pictures.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct CompanionScopeTests {
    let sandbox = Sandbox()
    let server = StubServer()

    /// Photo 1 is the user's own, 2 is in a folder shared with them; both are favourites of this day last year.
    func seed(_ library: LibraryStore, now: Date) throws {
        let yearAgo = try #require(Calendar.current.date(byAdding: .year, value: -1, to: now))
        try library.upsert([
            MediaItem(
                fileId: 1, path: "/Photos/a.jpg", mimeType: "image/jpeg", etag: "a", capturedAt: yearAgo, isFavorite: true),
            MediaItem(
                fileId: 2, path: "/Photos/Ben/b.jpg", mimeType: "image/jpeg", etag: "b", capturedAt: yearAgo.addingTimeInterval(60),
                isFavorite: true, mountType: "shared"),
        ])
        server.set { state in
            for id in 1...2 { state.downloads["/index.php/apps/photos/api/v1/preview/\(id)"] = Pictures.jpeg }
        }
    }

    @Test func theWatchGetsThePhotosOfTheView() async throws {
        defer { sandbox.remove() }
        let services = try AccountServices(
            account: makeAccount("alice", server: server.url.absoluteString), appPassword: "password", http: server.http(),
            features: ServerFeatures(serverVersion: ServerVersion(major: 33)), userAgent: "tests", layout: sandbox.layout,
            onUnauthorized: {})
        let now = Date()
        try seed(services.library, now: now)
        let outbox = sandbox.root.appending(path: "Outbox")

        let mine = await CompanionExport.watchDigest(
            services: services, filter: LibraryScopeFilter(scope: .mine), offersSwitch: true, directory: outbox, now: now)
        #expect(mine.photos.map(\.id) == [1])
        #expect(mine.scope == .mine)

        let all = await CompanionExport.watchDigest(services: services, filter: .all, offersSwitch: true, directory: outbox, now: now)
        #expect(Set(all.photos.map(\.id)) == [1, 2])
        #expect(all.scope == .all)

        // Nothing to choose between: the watch does not mention a view.
        let plain = await CompanionExport.watchDigest(services: services, directory: outbox, now: now)
        #expect(plain.scope == nil)
        #expect(plain.photos == all.photos)
    }

    @Test func framesAndDesktopPicturesShowTheView() async throws {
        defer { sandbox.remove() }
        let database = try AccountDatabase(url: sandbox.root.appending(path: "db.sqlite"))
        let library = LibraryStore(database: database)
        let collections = CollectionStore(database: database)
        let now = Date()
        try seed(library, now: now)
        for source in [AmbientSource.library, .favorites, .memories] {
            let mine = try await AmbientPhotos.items(
                source, library: library.scoped(LibraryScopeFilter(scope: .mine)), collections: collections, now: now)
            #expect(mine.map(\.fileId) == [1], "\(source)")
            let all = try await AmbientPhotos.items(source, library: library, collections: collections, now: now)
            #expect(Set(all.map(\.fileId)) == [1, 2], "\(source)")
        }
    }

    /// What a widget does: the choice "As in the app" reads the view from the account's database.
    @Test func withoutASessionTheViewComesFromTheDatabase() async throws {
        defer { sandbox.remove() }
        let url = sandbox.root.appending(path: "db.sqlite")
        let database = try AccountDatabase(url: url)
        try seed(LibraryStore(database: database), now: Date())
        try LibraryScopeSettings(selected: .mine).save(database)
        let widget = try AccountDatabase(url: url, readOnly: true)
        func photos(_ scope: LibraryScope?) throws -> [FileID] {
            try LibraryStore(database: widget, scope: .load(widget, scope: scope)).recentImages(limit: 10).map(\.fileId)
        }
        #expect(try photos(nil) == [1])
        #expect(try photos(.mine) == [1])
        #expect(try photos(.all) == [2, 1])
    }

    @Test func widgetsAreLoadedAgainOnceForTheAccountShown() async throws {
        defer { sandbox.remove() }
        let account = makeAccount("alice", server: server.url.absoluteString)
        try sandbox.keychain.set("password", for: Keychain.passwordKey(account.id.rawValue))
        try AccountRegistry(accounts: [account], activeAccountID: account.id).save(to: sandbox.layout.accountsFile)
        let defaults = try #require(UserDefaults(suiteName: "photos-core-tests-\(UUID().uuidString)"))
        let app = AppModel(
            appVersion: "1.0", layout: sandbox.layout, keychain: sandbox.keychain, defaults: defaults,
            httpConfiguration: server.configuration, system: .none)
        let model = try #require(app.session?.libraryScope)

        let follower = LibraryScopeFollower()
        follower.delay = .milliseconds(200)
        let (reloads, continuation) = AsyncStream.makeStream(of: Void.self)
        var count = 0
        follower.reloadWidgets = {
            count += 1
            continuation.yield()
        }
        follower.start { app.session }
        // Another account's change is not theirs.
        NotificationCenter.default.post(name: LibraryScopeModel.didChange, object: "bob@elsewhere")
        try await Task.sleep(for: .milliseconds(400))
        #expect(count == 0)
        model.scope = .mine
        model.scope = .all
        model.scope = .mine
        for await _ in reloads { break }
        try await Task.sleep(for: .milliseconds(400))
        #expect(count == 1)
        await app.session?.shutdown(closeDatabase: true)
    }

    @Test func theWatchAndThePhoneNameTheViewsAlike() {
        for scope in LibraryScope.allCases {
            #expect(WatchDigest.Scope(scope).rawValue == scope.rawValue)
            #expect(LibraryScope(WatchDigest.Scope(scope)) == scope)
        }
        #expect(WatchDigest.Scope.allCases.count == LibraryScope.allCases.count)
    }
}

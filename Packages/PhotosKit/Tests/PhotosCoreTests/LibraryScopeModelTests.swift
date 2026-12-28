// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Synchronization
import Testing

@testable import PhotosCore
@testable import PhotosDomain
@testable import PhotosModel
@testable import PhotosNetworking
@testable import PhotosStore

/// "My Photos" and "All Photos" as the app uses them (SPEC §23): the choice of this device, the folders on all devices,
/// and who hears of a change.
@Suite(.timeLimit(.minutes(1))) @MainActor struct LibraryScopeModelTests {
    let server = StubServer()
    let sandbox = Sandbox()
    nonisolated static let shares = "GET /ocs/v2.php/apps/files_sharing/api/v1/shares"

    func makeServices() throws -> AccountServices {
        try AccountServices(
            account: makeAccount("alice", server: server.url.absoluteString), appPassword: "password", http: server.http(),
            features: ServerFeatures(serverVersion: ServerVersion(major: 33)), userAgent: "tests", layout: sandbox.layout,
            onUnauthorized: {})
    }

    func makeModel(_ services: AccountServices) -> LibraryScopeModel {
        LibraryScopeModel(services: services, partners: PartnerTimelineModel(services: services))
    }

    /// A folder inside the timeline folders, so that nothing has to be read from the server for it.
    func share(_ id: Int, _ path: String) -> String {
        #"{"id":"\#(id)","share_type":0,"item_type":"folder","uid_owner":"anna","displayname_owner":"Anna","path":"\#(path)","file_target":"\#(path)","file_source":\#(id),"permissions":1}"#
    }

    func answer(_ shares: [String]) {
        let body = String(decoding: StubServer.ocs("[" + shares.joined(separator: ",") + "]"), as: UTF8.self)
        server.set { $0.responses[Self.shares] = StubServer.Stub(status: 200, body: body) }
    }

    @Test func theChoiceIsThereAtTheNextStartAndTheFoldersAreNotTouchedByIt() async throws {
        let services = try makeServices()
        let model = makeModel(services)
        #expect(model.scope == .all)
        #expect(!model.offersSwitch, "nothing that could differ")
        await model.setPersonalFolders(["/Photos/Me"])
        #expect(model.offersSwitch)
        model.scope = .mine
        #expect(model.filter == LibraryScopeFilter(scope: .mine, personalFolders: ["/Photos/Me"]))
        #expect(model.filter(for: .all) == .all)
        try await eventually { LibraryScopeSettings.load(services.database).selected == .mine }
        let next = makeModel(services)
        #expect(next.scope == .mine)
        #expect(next.personalFolders == ["/Photos/Me"])
    }

    @Test func aChangeIsAnnouncedOnceTheDatabaseHasIt() async throws {
        let services = try makeServices()
        let model = makeModel(services)
        let heard = Mutex<[LibraryScope]>([])
        let database = services.database
        let observer = NotificationCenter.default.addObserver(
            forName: LibraryScopeModel.didChange, object: services.account.id.rawValue, queue: nil
        ) { _ in
            heard.withLock { $0.append(LibraryScopeSettings.load(database).selected) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        model.scope = .mine
        try await eventually { heard.withLock { $0 } == [.mine] }
        model.scope = .mine
        await model.setPersonalFolders(["/Photos/Me"])
        #expect(heard.withLock { $0 }.count == 2, "the folders are a change too, the same view is not")
    }

    @Test func allSharedFoldersFollowTheServer() async throws {
        let services = try makeServices()
        let model = makeModel(services)
        answer([share(1, "/Photos/Anna"), share(2, "/Photos/Garden")])
        await model.setIncludesAllShared(true)
        #expect(model.partners.settings.included.map(\.path).sorted() == ["/Photos/Anna", "/Photos/Garden"])
        #expect(model.offersSwitch)
        #expect(services.partnerPaths.contains(directory: "/Photos/Garden/2025"))

        // One ended, another one came.
        answer([share(2, "/Photos/Garden"), share(3, "/Photos/New")])
        await model.afterSync()
        #expect(model.partners.settings.included.map(\.path).sorted() == ["/Photos/Garden", "/Photos/New"])

        // The list cannot be read: nothing changes.
        server.set { $0.responses[Self.shares] = StubServer.Stub(status: 500, body: "") }
        await model.afterSync()
        #expect(model.partners.settings.included.count == 2)

        await model.setIncludesAllShared(false)
        #expect(model.partners.settings.included.isEmpty)
    }

    @Test func theFoldersReachTheUsersOtherDevicesTheViewDoesNot() async throws {
        func store() -> SyncedSettingsStore {
            let connection = ServerConnection(serverURL: server.url, userId: "alice", loginName: "alice", appPassword: "x", userAgent: "t")
            return SyncedSettingsStore(
                files: AppDataFiles(dav: DAVClient(http: server.http(), connection: connection)), kind: .settings, localFile: nil,
                sendDelay: .seconds(3600))
        }
        let phone = LibraryScopeSync(store: store(), isEnabled: { true })
        let mac = LibraryScopeSync(store: store(), isEnabled: { true })
        let chosen = LibraryScopeSettings(selected: .mine, personalFolders: ["/Me"], includesAllShared: true)
        await phone.publish(chosen)
        #expect(!phone.store.snapshot().entries.keys.contains { $0.contains("selected") })

        await mac.store.merge(phone.store.snapshot())
        let taken = try #require(mac.takeOver(current: LibraryScopeSettings(selected: .all)))
        #expect(taken == LibraryScopeSettings(selected: .all, personalFolders: ["/Me"], includesAllShared: true))
        #expect(mac.takeOver(current: taken) == nil, "nothing new")

        // A device that chose before its settings were synced does not overrule the account.
        await mac.publishUnsynced(LibraryScopeSettings(personalFolders: ["/Other"]))
        #expect(mac.store.snapshot().value(LibraryScopeSync.foldersKey, as: [String].self) == ["/Me"])

        let off = LibraryScopeSync(store: mac.store, isEnabled: { false })
        #expect(off.takeOver(current: LibraryScopeSettings()) == nil)
    }

    func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }
}

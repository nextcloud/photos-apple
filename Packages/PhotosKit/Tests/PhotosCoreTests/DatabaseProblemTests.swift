// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Testing

@testable import PhotosCore
@testable import PhotosModel
@testable import PhotosNetworking
@testable import PhotosStore

/// An account whose database cannot be opened is still signed in (SPEC §5.4.2).
@MainActor
@Suite struct DatabaseProblemTests {
    let sandbox = Sandbox()
    let server = StubServer()
    let account: Account

    init() throws {
        account = makeAccount("alice", server: server.url.absoluteString)
        try sandbox.keychain.set("password", for: Keychain.passwordKey(account.id.rawValue))
        try AccountRegistry(accounts: [account], activeAccountID: account.id).save(to: sandbox.layout.accountsFile)
    }

    func start() throws -> AppModel {
        let defaults = try #require(UserDefaults(suiteName: "photos-core-tests-\(UUID().uuidString)"))
        return AppModel(
            appVersion: "1.0", layout: sandbox.layout, keychain: sandbox.keychain, defaults: defaults,
            httpConfiguration: server.configuration)
    }

    var file: URL { sandbox.layout.database(account.id) }

    @Test func aFileOutOfReachIsNotSignedOutAndIsRetried() async throws {
        defer { sandbox.remove() }
        // A directory in its place: SQLite cannot open it.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let app = try start()
        let session = try #require(app.session)
        #expect(session.services == nil)
        #expect(session.databaseProblem == .unavailable)
        #expect(!session.isSignedOut)
        #expect(!session.isLoginMissing)
        #expect(session.rebuiltDatabase == nil)

        // Still there when the user tries again; reachable when the app comes back to the front.
        app.retryDatabase()
        #expect(app.session?.databaseProblem == .unavailable)
        try FileManager.default.removeItem(at: file)
        app.session?.didBecomeActive()
        #expect(app.session?.databaseProblem == nil)
        #expect(app.session?.services != nil)
        await app.session?.shutdown(closeDatabase: true)
    }

    /// A damaged file is set aside and replaced without a question, and the user is told.
    @Test func aDamagedDatabaseIsRebuilt() async throws {
        defer { sandbox.remove() }
        try sandbox.write(String(repeating: "A", count: 10_000), to: file)
        let app = try start()
        let session = try #require(app.session)
        #expect(session.services != nil)
        #expect(session.databaseProblem == nil)
        let outcome = try #require(session.rebuiltDatabase)
        let aside = try #require(outcome.setAside)
        #expect(FileManager.default.fileExists(atPath: aside.path(percentEncoded: false)))
        #expect(!outcome.isComplete)
        #expect(outcome.explanation.contains("could not be read"))
        await session.shutdown(closeDatabase: true)
    }

    /// A file that is no damage SQLite reports (here: tables of another program) is only replaced when the user says so.
    @Test func anotherProblemIsRebuiltOnRequest() async throws {
        defer { sandbox.remove() }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let other = try DatabaseQueue(path: file.path(percentEncoded: false))
        try await other.write { db in try db.execute(sql: "CREATE TABLE media(x)") }
        try other.close()
        let app = try start()
        guard case .other = app.session?.databaseProblem else {
            Issue.record("\(String(describing: app.session?.databaseProblem))")
            return
        }
        #expect(app.session?.databaseProblem?.offersRebuild == true)
        app.retryDatabase(rebuilding: true)
        #expect(app.session?.databaseProblem == nil)
        #expect(app.session?.services != nil)
        #expect(app.session?.rebuiltDatabase?.setAside != nil)
        await app.session?.shutdown(closeDatabase: true)
    }

    @Test func theRevisionFollowsTheLibraryAfterASync() async throws {
        defer { sandbox.remove() }
        let app = try start()
        let session = try #require(app.session)
        await session.syncNow()
        let before = session.libraryRevision
        try session.services?.library.upsert([MediaItem(fileId: 1, path: "/a.jpg", mimeType: "image/jpeg", etag: "e")])
        #expect(session.libraryRevision == before)
        await session.syncNow()
        #expect(await eventually { session.libraryRevision > before })
        let after = session.libraryRevision
        await session.syncNow()
        #expect(await eventually { !session.syncStatus.isWorking })
        #expect(session.libraryRevision == after)
        await session.shutdown(closeDatabase: true)
    }
}

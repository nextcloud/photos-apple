// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Synchronization
import Testing

@testable import PhotosBackup
@testable import PhotosCore
@testable import PhotosModel
@testable import PhotosNetworking

/// An accounts file that is there and cannot be read is not "nobody is logged in" (SPEC §8).
@MainActor
@Suite(.timeLimit(.minutes(5))) struct AccountsFileTests {
    let sandbox = Sandbox()
    let server = StubServer()

    func makeApp(system: SystemTraces = .none) throws -> AppModel {
        let suite = "photos-core-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return AppModel(
            appVersion: "1.0", layout: sandbox.layout, keychain: sandbox.keychain, defaults: defaults,
            httpConfiguration: server.configuration, system: system)
    }

    /// An account with a certificate the user trusted and a backup that is on.
    func store() throws -> Account {
        let account = makeAccount("alice", server: server.url.absoluteString)
        try sandbox.keychain.set("password", for: Keychain.passwordKey(account.id.rawValue))
        try AccountRegistry(accounts: [account], activeAccountID: account.id).save(to: sandbox.layout.accountsFile)
        try TrustStore(directory: sandbox.layout.certificates).trust(certificate: Data([1]), for: server.host)
        var backup = BackupSettings()
        backup.accountId = account.id
        backup.isEnabled = true
        try backup.save(to: sandbox.layout.backupSettingsFile)
        return account
    }

    func setReadable(_ readable: Bool) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: readable ? 0o600 : 0o000], ofItemAtPath: sandbox.layout.accountsFile.path(percentEncoded: false))
    }

    func setAsideFiles() -> [String] { sandbox.files().filter { $0.contains("accounts-damaged-") } }

    @Test func missingUnreadableAndDamagedAreTold() throws {
        defer { sandbox.remove() }
        let file = sandbox.layout.accountsFile
        #expect(AccountRegistry.read(from: file) == .missing)
        let account = try store()
        #expect(AccountRegistry.read(from: file) == .accounts(AccountRegistry(accounts: [account], activeAccountID: account.id)))
        try setReadable(false)
        #expect(AccountRegistry.read(from: file) == .unreadable)
        #expect(throws: CocoaError.self) { try AccountRegistry().save(to: file) }
        try setReadable(true)
        #expect(AccountRegistry.load(from: file).accounts == [account])
        try sandbox.write("{\"accounts\": [", to: file)
        #expect(AccountRegistry.read(from: file) == .damaged)
        try AccountRegistry().save(to: file)
        #expect(setAsideFiles().count == 1)
        #expect(AccountRegistry.read(from: file) == .accounts(AccountRegistry()))
    }

    @Test func anUnreadableFileIsWaitedForAndNothingIsLost() async throws {
        defer { sandbox.remove() }
        let account = try store()
        try setReadable(false)

        let app = try makeApp()

        #expect(app.accountsUnavailable)
        #expect(!app.needsLogin)
        #expect(app.session == nil)
        #expect(!app.retryAccounts())
        #expect(BackupSettings.load(from: sandbox.layout.backupSettingsFile).isEnabled)
        #expect(TrustStore(directory: sandbox.layout.certificates).trustedHosts == [server.host])

        try setReadable(true)
        #expect(app.retryAccounts())
        #expect(!app.accountsUnavailable)
        #expect(app.accounts == [account])
        #expect(app.session?.account.id == account.id)
        #expect(app.backup.settings.isEnabled)
        await app.session?.shutdown(closeDatabase: true)
    }

    @Test func aDamagedFileIsKeptAside() async throws {
        defer { sandbox.remove() }
        _ = try store()
        try sandbox.write("no json", to: sandbox.layout.accountsFile)

        let app = try makeApp()

        #expect(app.needsLogin)
        let kept = try #require(setAsideFiles().first)
        #expect(try String(contentsOf: sandbox.layout.container.appending(path: kept), encoding: .utf8) == "no json")
        #expect(BackupSettings.load(from: sandbox.layout.backupSettingsFile).isEnabled)

        // It names servers and users: it goes with the last account.
        try await app.addAccount(
            LoginService.Credentials(serverURL: server.url, loginName: "alice", appPassword: "pw"), askForNotifications: false)
        await app.removeAccount(try #require(app.activeAccount).id)
        #expect(setAsideFiles() == [])
    }

    @Test func removingAnAccountRemovesItsCopiesElsewhere() async throws {
        defer { sandbox.remove() }
        let removed = Mutex<[String]>([])
        var system = SystemTraces.none
        system.removeCopies = { id, isLast in removed.withLock { $0.append("\(id.rawValue) \(isLast)") } }
        let account = try store()
        try sandbox.write(to: sandbox.layout.container.appending(path: "\(TopShelfManifest.directoryName)/1.jpg"))
        let app = try makeApp(system: system)
        await app.removeAccount(account.id)
        #expect(removed.withLock { $0 } == ["\(account.id.rawValue) true"])
        #expect(!sandbox.files().contains { $0.contains(TopShelfManifest.directoryName) })
    }
}

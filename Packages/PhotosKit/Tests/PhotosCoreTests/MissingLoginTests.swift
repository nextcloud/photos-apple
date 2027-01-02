// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Security
import Testing

@testable import PhotosCore
@testable import PhotosModel
@testable import PhotosNetworking

/// A login whose app password the keychain cannot keep is reported as such, not as one the server revoked.
@MainActor
@Suite struct MissingLoginTests {
    /// An unsigned build has no keychain entitlement: the last keychain refusing too is an error, not a silent success.
    @Test func aKeychainWithoutEntitlementFailsTheWrite() throws {
        #expect(try Keychain.isStored(errSecSuccess, lastAttempt: false))
        #expect(try Keychain.isStored(errSecSuccess, lastAttempt: true))
        #expect(try !Keychain.isStored(errSecMissingEntitlement, lastAttempt: false))
        #expect(throws: Keychain.KeychainError.status(errSecMissingEntitlement)) {
            try Keychain.isStored(errSecMissingEntitlement, lastAttempt: true)
        }
        #expect(throws: Keychain.KeychainError.status(errSecDuplicateItem)) {
            try Keychain.isStored(errSecDuplicateItem, lastAttempt: false)
        }
        // The system's error number as it is, not grouped like a quantity ("-34.018").
        #expect(Keychain.KeychainError.status(errSecMissingEntitlement).localizedDescription.contains("(error -34018)"))
    }

    /// A login whose app password cannot be stored fails with that reason; no account is added, and the app password the
    /// server granted is revoked again.
    @Test func aLoginThatCannotBeStoredFailsAndIsRevoked() async throws {
        let sandbox = Sandbox()
        let server = StubServer()
        defer { sandbox.remove() }
        // A file where the secret store's directory should be: nothing can be written.
        try sandbox.write(to: sandbox.secrets)
        let defaults = try #require(UserDefaults(suiteName: "photos-core-tests-\(UUID().uuidString)"))
        let app = AppModel(
            appVersion: "1.0", layout: sandbox.layout, keychain: sandbox.keychain, defaults: defaults,
            httpConfiguration: server.configuration)
        await #expect(throws: (any Error).self) {
            try await app.addAccount(
                LoginService.Credentials(serverURL: server.url, loginName: "alice", appPassword: "pw"), askForNotifications: false)
        }
        #expect(app.accounts.isEmpty)
        #expect(app.session == nil)
        #expect(server.lines(containing: "core/apppassword") == ["DELETE /ocs/v2.php/core/apppassword"])
    }

    /// The app as it starts with this account; requests go to a stub server.
    func app(with account: Account, sandbox: Sandbox, server: StubServer) throws -> AppModel {
        try AccountRegistry(accounts: [account], activeAccountID: account.id).save(to: sandbox.layout.accountsFile)
        let defaults = try #require(UserDefaults(suiteName: "photos-core-tests-\(UUID().uuidString)"))
        return AppModel(
            appVersion: "1.0", layout: sandbox.layout, keychain: sandbox.keychain, defaults: defaults,
            httpConfiguration: server.configuration)
    }

    @Test func anAccountWithoutPasswordIsMissingItsLogin() throws {
        let sandbox = Sandbox()
        let server = StubServer()
        defer { sandbox.remove() }
        let account = makeAccount("alice", server: server.url.absoluteString)
        let session = try #require(try app(with: account, sandbox: sandbox, server: server).session)
        #expect(session.isSignedOut)
        #expect(session.isLoginMissing)
    }

    @Test func aRevokedLoginIsNotAMissingOne() throws {
        let sandbox = Sandbox()
        let server = StubServer()
        defer { sandbox.remove() }
        var account = makeAccount("bob", server: server.url.absoluteString)
        account.isSignedOut = true
        try sandbox.keychain.set("password", for: Keychain.passwordKey(account.id.rawValue))
        let revoked = try #require(try app(with: account, sandbox: sandbox, server: server).session)
        #expect(revoked.isSignedOut)
        #expect(!revoked.isLoginMissing)
    }

    @Test func aStoredLoginIsNeither() throws {
        let sandbox = Sandbox()
        let server = StubServer()
        defer { sandbox.remove() }
        let account = makeAccount("carol", server: server.url.absoluteString)
        try sandbox.keychain.set("password", for: Keychain.passwordKey(account.id.rawValue))
        let session = try #require(try app(with: account, sandbox: sandbox, server: server).session)
        #expect(!session.isLoginMissing)
        session.stop()
    }
}

/// The file store that unsigned Debug builds use when the keychain refuses items (missing entitlement): the app
/// password is saved in the app's container, survives a relaunch and is removed again.
@Suite struct KeychainFallbackTests {
    @Test func secretsRoundTripAndSurviveARelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "photos-keychain-fallback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Keychain.passwordKey("alice https://cloud.example.com")

        let firstLaunch = Keychain(service: "com.nextcloud.photos", fileStore: directory)
        try firstLaunch.set("app-password", for: key)
        #expect(firstLaunch.string(for: key) == "app-password")
        #expect(firstLaunch.data(for: "missing") == nil)

        // A new process (new instance) reads the same file from the container.
        let secondLaunch = Keychain(service: "com.nextcloud.photos", fileStore: directory)
        #expect(secondLaunch.string(for: key) == "app-password")

        // Writing again replaces the value; accounts with other keys stay apart.
        try secondLaunch.set("new-password", for: key)
        #expect(secondLaunch.string(for: key) == "new-password")
        #expect(secondLaunch.string(for: Keychain.pushRegistrationKey("other")) == nil)

        secondLaunch.delete(key)
        #expect(secondLaunch.string(for: key) == nil)
    }

    #if DEBUG
        /// The choice of store: only a missing keychain entitlement falls back; a forced file store wins for verification.
        /// (Debug only: `usesDevelopmentStore` is debug-only, so optimised benchmark runs can compile the tests.)
        @Test func developmentStoreIsOnlyChosenWithoutEntitlementOrWhenForced() {
            #expect(!Keychain.usesDevelopmentStore(forced: false, probeStatus: errSecSuccess))
            #expect(!Keychain.usesDevelopmentStore(forced: false, probeStatus: errSecDuplicateItem))
            #expect(!Keychain.usesDevelopmentStore(forced: false, probeStatus: errSecInteractionNotAllowed))
            #expect(Keychain.usesDevelopmentStore(forced: false, probeStatus: errSecMissingEntitlement))
            #expect(Keychain.usesDevelopmentStore(forced: true, probeStatus: errSecSuccess))
        }
    #endif

    @Test func aKeyThatCannotBeWrittenThrows() throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        // A file where the secret store's directory should be: nothing can be written.
        try sandbox.write(to: sandbox.secrets)
        let keychain = Keychain(service: "com.nextcloud.photos", fileStore: sandbox.secrets)
        #expect(throws: (any Error).self) {
            try keychain.set("app-password", for: Keychain.passwordKey("alice"))
        }
    }
}

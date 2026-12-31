// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Synchronization
import Testing

@testable import PhotosCore
@testable import PhotosModel
@testable import PhotosNetworking

/// P0.1: the persistent app password and session recovery under time, restarts, temporary failures, concurrent
/// requests and repeated 401 answers.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5))) struct AuthenticationReliabilityTests {
    func makeApp(sandbox: Sandbox, server: StubServer) -> AppModel {
        let suite = "photos-auth-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return AppModel(
            appVersion: "1.0", layout: sandbox.layout, keychain: sandbox.keychain, defaults: defaults,
            httpConfiguration: server.configuration)
    }

    func login(_ app: AppModel, server: StubServer, password: String = "app-password") async throws -> Account {
        try await app.addAccount(
            LoginService.Credentials(serverURL: server.url, loginName: "alice", appPassword: password),
            askForNotifications: false, offerBackup: false, welcome: false)
        return try #require(app.activeAccount)
    }

    /// The stored credential is a persistent app password: nothing in the client expires it with time. A simulated
    /// clock moves through 2, 5, 15, 30, 60 minutes and 24 hours; a 401 at each point is verified as temporary or valid,
    /// and the header is always derived from the stored password.
    @Test func credentialsDoNotExpireWithTimeAndTheStoredPasswordStaysInTheHeader() {
        let connection = ServerConnection(
            serverURL: URL(string: "https://cloud.example.com")!, userId: "alice", loginName: "alice",
            appPassword: "app-password", userAgent: "tests")
        let expected = "Basic " + Data("alice:app-password".utf8).base64EncodedString()
        let telemetry = AuthTelemetry()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        telemetry.recordAuthenticated(now: start)
        var recoveries = 0
        for minutes in [2, 5, 15, 30, 60, 24 * 60] {
            let elapsed = start.addingTimeInterval(Double(minutes) * 60)
            telemetry.recordChallenge(now: elapsed)
            #expect(telemetry.snapshot().state == .verifying)
            telemetry.recordVerification(.verified, now: elapsed.addingTimeInterval(1))
            recoveries += 1
            #expect(telemetry.snapshot().state == .signedIn)
            #expect(telemetry.snapshot().recoveries == recoveries)
            #expect(telemetry.snapshot().lastSuccess == elapsed.addingTimeInterval(1))
            #expect(connection.standardHeaders["Authorization"] == expected)
        }
    }

    @Test func authTelemetryDistinguishesTemporaryRecoveryAndRejection() {
        let telemetry = AuthTelemetry()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        telemetry.recordAuthenticated(now: t0)
        #expect(telemetry.snapshot().state == .signedIn)

        telemetry.recordChallenge(now: t0.addingTimeInterval(120))
        #expect(telemetry.snapshot().state == .verifying)
        #expect(telemetry.snapshot().lastFailure == "HTTP 401")
        #expect(telemetry.snapshot().challenges == 1)

        telemetry.recordVerification(.temporary(reason: "maintenance mode"), now: t0.addingTimeInterval(121))
        #expect(telemetry.snapshot().state == .signedIn)
        #expect(telemetry.snapshot().lastFailure == "Verification failed: maintenance mode")
        #expect(telemetry.snapshot().verifications == 1)
        #expect(telemetry.snapshot().recoveries == 0)

        telemetry.recordVerification(.verified, now: t0.addingTimeInterval(122))
        #expect(telemetry.snapshot().state == .signedIn)
        #expect(telemetry.snapshot().recoveries == 1)
        #expect(telemetry.snapshot().lastFailure == "HTTP 401 (app password verified valid)")

        telemetry.recordVerification(.rejected, now: t0.addingTimeInterval(123))
        #expect(telemetry.snapshot().state == .signedOut)
        #expect(telemetry.snapshot().lastFailure == "HTTP 401 (app password rejected)")
        #expect(telemetry.snapshot().verifications == 3)
    }

    /// A successful login stores the app password in the keychain. A new process (new AppModel, same container and
    /// keychain) restores the account and sends the same persistent credential for concurrent API and upload requests.
    @Test func persistentAppPasswordSurvivesRestartAndAuthenticatesConcurrentRequests() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let server = StubServer()
        let expectedAuth = "Basic " + Data("alice:app-password".utf8).base64EncodedString()
        do {
            let app = makeApp(sandbox: sandbox, server: server)
            let account = try await login(app, server: server)
            #expect(sandbox.keychain.string(for: Keychain.passwordKey(account.id.rawValue)) == "app-password")
            let session = try #require(app.session)
            #expect(!session.isSignedOut)
            let services = try #require(session.services)
            _ = try await services.ocs.request("GET", "ocs/v2.php/cloud/user", as: AccountAPI.Profile.self)
            #expect(services.authTelemetry.snapshot().state == .signedIn)
            #expect(services.authTelemetry.snapshot().lastSuccess != nil)
            await session.shutdown(closeDatabase: true)
        }
        // Next launch: only the container and the keychain remain.
        server.set { $0.requests = [] }
        let relaunched = makeApp(sandbox: sandbox, server: server)
        #expect(relaunched.accounts.count == 1)
        let session = try #require(relaunched.session)
        #expect(!session.isSignedOut)
        #expect(!session.isLoginMissing)
        let services = try #require(session.services)
        _ = try await services.ocs.request("GET", "ocs/v2.php/cloud/user", as: AccountAPI.Profile.self)

        // Twelve parallel authenticated API requests all send the stored app password.
        try await withThrowingTaskGroup(of: AccountAPI.Profile.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    try await services.ocs.request("GET", "ocs/v2.php/cloud/user", as: AccountAPI.Profile.self)
                }
            }
            for try await profile in group { #expect(profile.id == "alice") }
        }
        // An upload uses the same credential.
        server.set { $0.responses["PUT /remote.php/dav/files/alice/Photos/upload.jpg"] = StubServer.Stub(status: 201, body: "") }
        let upload = try await services.dav.put(services.connection.filesURL("/Photos/upload.jpg"), data: Data("x".utf8))
        #expect(upload.status == 201)
        let authenticated = server.requests.filter {
            $0.path == "/ocs/v2.php/cloud/user" || $0.line == "PUT /remote.php/dav/files/alice/Photos/upload.jpg"
        }
        #expect(authenticated.count >= 14)
        #expect(authenticated.allSatisfy { $0.authorization == expectedAuth })

        // A foreground transition neither drops nor rewrites the credential.
        session.didBecomeActive()
        #expect(!session.isSignedOut)
        #expect(sandbox.keychain.string(for: Keychain.passwordKey(try #require(relaunched.activeAccount).id.rawValue)) == "app-password")
        await session.shutdown(closeDatabase: true)
    }

    /// Temporary server failures while verifying a 401 never log the user out and never delete the app password.
    @Test(arguments: [500, 429, 503, 403])
    func temporaryVerificationFailuresKeepCredentials(status: Int) async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let server = StubServer()
        let app = makeApp(sandbox: sandbox, server: server)
        let account = try await login(app, server: server)
        let session = try #require(app.session)
        server.set {
            $0.requests = []
            $0.responses["GET /ocs/v2.php/cloud/user"] = StubServer.Stub(status: status, body: "")
        }

        await app.handleUnauthorized(account.id)

        #expect(app.accounts.first?.isSignedOut == false)
        #expect(!session.isSignedOut)
        #expect(sandbox.keychain.string(for: Keychain.passwordKey(account.id.rawValue)) == "app-password")
        let snapshot = try #require(session.services?.authTelemetry.snapshot())
        #expect(snapshot.state == .signedIn)
        #expect(snapshot.verifications == 1)
        #expect(snapshot.lastFailure?.hasPrefix("Verification failed:") == true)
        // No retry loop: one profile check, and the session is kept.
        #expect(server.requests.filter { $0.line == "GET /ocs/v2.php/cloud/user" }.count == 1)
        await session.shutdown(closeDatabase: true)
    }

    /// Only a confirmed 401 signs out. The keychain entry and the local data stay until the user removes the account.
    @Test func confirmedRejectionSignsOutButKeepsStoredPasswordAndData() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let server = StubServer()
        let app = makeApp(sandbox: sandbox, server: server)
        let account = try await login(app, server: server)
        let session = try #require(app.session)
        server.set {
            $0.requests = []
            $0.unauthorized = true
        }

        await app.handleUnauthorized(account.id)

        #expect(app.accounts.first?.isSignedOut == true)
        #expect(session.account.isSignedOut)
        #expect(sandbox.keychain.string(for: Keychain.passwordKey(account.id.rawValue)) == "app-password")
        #expect(FileManager.default.fileExists(atPath: sandbox.layout.database(account.id).path(percentEncoded: false)))
        let snapshot = try #require(session.services?.authTelemetry.snapshot())
        #expect(snapshot.state == .signedOut)
        #expect(snapshot.lastFailure == "HTTP 401 (app password rejected)")
        #expect(snapshot.verifications == 1)
        await session.shutdown(closeDatabase: true)
    }

    /// Concurrent 401s trigger one verification only. When the password is still valid, queued work resumes and sync
    /// continues without waiting for the periodic interval; repeating the 401 within the cooldown does nothing.
    @Test func concurrent401VerificationIsCoalescedAndResumesSync() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let server = StubServer()
        let app = makeApp(sandbox: sandbox, server: server)
        let account = try await login(app, server: server)
        let session = try #require(app.session)
        server.set { $0.requests = [] }

        let calls = (0..<10).map { _ in Task { @MainActor in await app.handleUnauthorized(account.id) } }
        for call in calls { await call.value }

        #expect(server.requests.filter { $0.line == "GET /ocs/v2.php/cloud/user" }.count == 1)
        let snapshot = try #require(session.services?.authTelemetry.snapshot())
        #expect(snapshot.verifications == 1)
        #expect(snapshot.challenges == 1)
        #expect(snapshot.recoveries == 1)
        #expect(snapshot.state == .signedIn)
        #expect(!app.accounts[0].isSignedOut)
        // The valid verification resumed sync at once (a DAV request followed the profile check).
        #expect(server.requests.contains { $0.method == "PROPFIND" || $0.method == "SEARCH" })

        // A repeated 401 in the cooldown does nothing: no profile check and the state does not stay "verifying".
        await app.handleUnauthorized(account.id)
        #expect(server.requests.filter { $0.line == "GET /ocs/v2.php/cloud/user" }.count == 1)
        #expect(session.services?.authTelemetry.snapshot().state == .signedIn)
        #expect(session.services?.authTelemetry.snapshot().challenges == 1)
        await session.shutdown(closeDatabase: true)
    }

    /// An interrupted initial sync (saved cursor) schedules a retry by itself when a cancellation publishes idle
    /// without a last sync, and a working status cancels a waiting retry. Retry delays are injectable for tests;
    /// production uses 5/15/30/60/120 s.
    @Test func interruptedInitialSyncRetryIsScheduledAndCancelled() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let server = StubServer()
        let app = makeApp(sandbox: sandbox, server: server)
        _ = try await login(app, server: server)
        let session = try #require(app.session)
        let services = try #require(session.services)
        // Let the automatic launch sync settle into its failed state first (the stub has no DAV files).
        let settled = await eventually(timeout: .seconds(10)) {
            if case .failed = session.syncStatus { return true }
            return false
        }
        #expect(settled)
        #expect(
            SessionModel.defaultSyncRetryDelays == [.seconds(5), .seconds(15), .seconds(30), .seconds(60), .seconds(120)])
        try services.database.setSyncValue("initialCursor", "1700000000")
        #expect(session.hasPartialInitialSync())
        session.cancelSyncRetry(reset: true)
        server.set { $0.requests = [] }

        // A waiting retry is cancelled by a working status.
        session.syncRetryDelays = [.milliseconds(200)]
        session.syncStatusChanged(from: .idle(lastSync: Date()), to: .offline(lastSync: nil))
        #expect(session.isSyncRetryScheduled)
        session.syncStatusChanged(from: .offline(lastSync: nil), to: .syncing)
        #expect(!session.isSyncRetryScheduled)
        try? await Task.sleep(for: .milliseconds(350))
        // Only file sync requests count: startup jobs (folder rules, smart albums, address books) read the hidden
        // `.nextcloud-photos` folder or other services and can still answer on the stub.
        func syncRequested() -> Bool {
            server.requests.contains { request in
                request.line.hasPrefix("SEARCH ")
                    || (request.method == "PROPFIND" && request.path.hasPrefix("/remote.php/dav/files/")
                        && !request.path.contains("/.nextcloud-photos"))
            }
        }
        let ranAfterCancel = syncRequested()
        #expect(!ranAfterCancel, "a cancelled retry must not sync: \(server.requests.map(\.line))")

        // Idle without a last sync (cancelled initial sync) still schedules the retry.
        server.set { $0.requests = [] }
        session.cancelSyncRetry(reset: true)
        session.syncRetryDelays = [.milliseconds(30), .seconds(60)]
        session.syncStatusChanged(from: .syncing, to: .idle(lastSync: nil))
        #expect(session.isSyncRetryScheduled)
        let retried = await eventually(timeout: .seconds(5)) {
            syncRequested()
        }
        #expect(retried, "the interrupted initial sync retried without a foreground event")
        session.cancelSyncRetry(reset: true)
        await session.shutdown(closeDatabase: true)
    }

    /// Diagnostics expose auth and sync state without account strings or credentials (P0.4).
    @Test func diagnosticsExposeAuthAndSyncStateWithoutSecrets() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let server = StubServer()
        let app = makeApp(sandbox: sandbox, server: server)
        _ = try await login(app, server: server)
        let session = try #require(app.session)
        let services = try #require(session.services)
        _ = try await services.ocs.request("GET", "ocs/v2.php/cloud/user", as: AccountAPI.Profile.self)

        let context = Diagnostics.context(app: app, session: session)
        let text = context.state.joined(separator: "\n")
        for expected in [
            "Auth state: signed in", "Last auth failure: none", "Last successful authenticated request:",
            "Auth verifications:", "Initial sync complete:", "Historical backfill:", "Backfill progress:", "Sync cursor:",
            "Sync counters:", "Indexed items:", "Indexed dates:", "Failed sync batches:", "Retry status:", "Pending changes:",
        ] {
            #expect(text.contains(expected), "\(expected) missing in:\n\(text)")
        }
        #expect(!text.contains("app-password"))
        #expect(!text.contains(server.host))
        #expect(!text.contains("alice"))
        let report = Diagnostics.report(
            context: context, entries: [], hours: 1, now: Date(timeIntervalSince1970: 1_800_000_000))
        for expected in ["Auth state:", "Historical backfill:", "Sync counters:", "Indexed dates:", "Retry status:"] {
            #expect(report.contains(expected))
        }
        for secret in ["app-password", server.host, "alice"] { #expect(!report.contains(secret), "\(secret)") }
        await session.shutdown(closeDatabase: true)
    }
}

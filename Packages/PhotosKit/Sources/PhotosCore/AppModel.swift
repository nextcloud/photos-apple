// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import OSLog
import Observation
import PhotosMedia
import PhotosModel
import PhotosNetworking
import Security

#if canImport(WidgetKit)
    import WidgetKit
#endif

/// App-wide state: accounts, the active session, login.
@MainActor
@Observable
public final class AppModel {
    public private(set) var registry: AccountRegistry
    public private(set) var session: SessionModel?
    /// The accounts file is there and cannot be read now (`AccountRegistry.Stored.unreadable`): the app is not logged out, it
    /// waits. Nothing is written or cleaned up meanwhile; `retryAccounts()` looks again.
    public private(set) var accountsUnavailable = false
    /// The accounts are not known at this launch (unreadable or damaged file): what belongs to accounts that are not in the
    /// list must not be taken for leftovers.
    @ObservationIgnored private(set) var accountsUncertain = false
    @ObservationIgnored private var protectedDataObserver: (any NSObjectProtocol)?
    /// A destination requested from outside (notification tap, widget, deep link), consumed by the main view.
    public var requestedDestination: String?
    /// A link from outside that needs the user's answer before it opens: it names another account, an account that is not
    /// logged in here, or a public album (`AppModel+Links.swift`).
    public var linkPrompt: LinkPrompt?
    /// What the organisation's device management sets (SPEC §5.1.9), kept current while the app runs (`AppModel+Managed.swift`).
    public internal(set) var managed: ManagedConfiguration
    @ObservationIgnored var managedObserver: (any NSObjectProtocol)?
    /// Text for the search tab (iPhone, iPad, Vision Pro), from a search link or the "Search photos" intent; the tab takes it.
    public var requestedSearch: String?
    /// The Notifications switch in Settings. Change it with `setPushEnabled(_:)`.
    public private(set) var pushEnabled: Bool
    /// After the first login on iPhone and iPad: the app offers backup before it asks for notifications. The UI shows the
    /// offer while this is true and calls `finishBackupOffer()`.
    public private(set) var offersBackup = false
    @ObservationIgnored private var asksForNotificationsAfterOffer = false
    /// The first account was just added: the window plays its short welcome into the Library (SPEC §17.6.3), then calls
    /// `finishWelcome()`. The backup offer waits for it.
    public private(set) var welcomesFirstLogin = false
    @ObservationIgnored private var deviceToken: Data?
    @ObservationIgnored private var unauthorizedChecks: Set<AccountID> = []
    /// When a 401 verification last started for an account. Bounds repeated profile checks (and sync resumes) so a
    /// stale or recurring 401 cannot start a request or sync loop.
    @ObservationIgnored private var lastAuthVerification: [AccountID: Date] = [:]
    /// Start times of the last minute's 401 verifications per account: at most three per minute.
    @ObservationIgnored private var authVerificationHistory: [AccountID: [Date]] = [:]
    /// Sessions that were replaced and are still shutting down.
    @ObservationIgnored private var retiring: [ObjectIdentifier: Task<Void, Never>] = [:]
    public let http: HTTPClient
    public let keychain: Keychain
    public let userAgent: String
    public let appVersion: String
    /// The app's backup; it belongs to one account and runs independently of the active session.
    public let backup: BackupModel
    /// The background transfer session for backup uploads, where the app has one (iOS).
    @ObservationIgnored let backgroundUploads: (any BackgroundUploading)?
    @ObservationIgnored let layout: StorageLayout
    @ObservationIgnored let defaults: UserDefaults
    /// Notifications and widgets: what an account leaves outside the app's files.
    @ObservationIgnored let system: SystemTraces
    @ObservationIgnored private let logger = Logger(subsystem: "com.nextcloud.photos", category: "app")

    public convenience init(appVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0") {
        LaunchMetrics.shared.reached(.appCode)
        self.init(
            appVersion: appVersion, layout: AppPaths.layout, keychain: Keychain(), defaults: .standard,
            backgroundUploads: AppModel.systemBackgroundUploads, system: .live)
        keychain.restrictToThisDevice(defaults: .standard)
        // Managed settings that arrived while the app was not running, then every change while it runs.
        applyManagedConfiguration()
        observeManagedConfiguration()
        Diagnostics.removeExports()
        if TemporaryFiles.isPrivate { TemporaryFiles.sweep() }
        // Uploads of shares whose extension has ended go on in the app (SPEC §7.24).
        resumeShareUploads()
        // The backup widget, the Control Center controls and the Live Activity follow the backup; the Mac's desktop
        // pictures go on rotating (SPEC §15.4).
        if Bundle.main.bundleURL.pathExtension == "app" {
            BackupPresence.shared.start(backup)
            DatabaseSuspension.shared.start { [weak self] in
                guard let self else { return false }
                return self.backup.status.isRunning || self.session?.syncStatus.isWorking == true
            }
            #if os(macOS)
                DesktopPictures.shared.attach(self)
            #endif
        }
        // The log that survives restarts gets this run's entries every few minutes (and when the app goes to the
        // background, `RootView`), so a crash loses at most the last few minutes. Not at once: reading the system log
        // waits for the log daemon for up to a second, and at launch that held a thread the first screen needed
        // (SPEC §20.6).
        Task { [weak self] in
            var delay = Diagnostics.firstPersistDelay
            while !Task.isCancelled {
                try? await Task.sleep(for: delay)
                delay = Diagnostics.persistInterval
                guard let self, !Task.isCancelled else { return }
                await Diagnostics.persistLog(app: self)
            }
        }
        #if DEBUG
            // Development and UI tests: PHOTOS_DEBUG_LOGIN=nc://login/server:…&user:…&password:… signs in without a browser
            // (and without the notification permission prompt).
            if needsLogin, let link = ProcessInfo.processInfo.environment["PHOTOS_DEBUG_LOGIN"],
                let credentials = LoginService.parseLoginURL(link)
            {
                // PHOTOS_DEBUG_OFFER_BACKUP=1 shows the backup offer of a first login (UI tests don't want it).
                let offer = ProcessInfo.processInfo.environment["PHOTOS_DEBUG_OFFER_BACKUP"] != nil
                // PHOTOS_DEBUG_WELCOME=transition plays the welcome of a first login (UI tests don't want it either).
                let welcome = ProcessInfo.processInfo.environment["PHOTOS_DEBUG_WELCOME"] == "transition"
                Task {
                    do {
                        try await self.addAccount(credentials, askForNotifications: false, offerBackup: offer, welcome: welcome)
                    } catch {
                        self.logger.error("debug login failed: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
            // PHOTOS_DEBUG_BACKUP=<folder> turns backup on into that folder for the account on screen, whether it was just
            // logged in or was there already (an earlier UI test logged in) (simulator runs of SPEC §21.1).
            if let folder = ProcessInfo.processInfo.environment["PHOTOS_DEBUG_BACKUP"] {
                Task { await self.debugEnableBackup(folder: folder) }
            }
        #endif
        LaunchMetrics.shared.reached(.appModel)
    }

    /// Everything the model touches is passed in, so tests can run it in a temporary directory against a stubbed server.
    init(
        appVersion: String, layout: StorageLayout, keychain: Keychain, defaults: UserDefaults,
        httpConfiguration: URLSessionConfiguration = HTTPClient.defaultConfiguration(),
        backgroundUploads: BackgroundUploadsFactory? = nil, system: SystemTraces = .none
    ) {
        self.appVersion = appVersion
        self.system = system
        self.userAgent = UserAgent.make(appVersion: appVersion)
        self.keychain = keychain
        self.layout = layout
        self.defaults = defaults
        self.pushEnabled = PushNotifications.isEnabled(defaults)
        self.managed = ManagedConfiguration.current(defaults)
        let credentials: ClientCredentialProvider = { host in AppModel.clientCredential(host: host, keychain: keychain) }
        self.http = AppModel.makeHTTPClient(layout: layout, keychain: keychain, configuration: httpConfiguration)
        self.backgroundUploads = backgroundUploads?(http.trustStore, credentials)
        let registry: AccountRegistry
        switch AccountRegistry.read(from: layout.accountsFile) {
        case .accounts(let stored): registry = stored
        case .missing: registry = AccountRegistry()
        case .unreadable:
            logger.error("the accounts file cannot be read now; waiting for it")
            registry = AccountRegistry()
            accountsUnavailable = true
            accountsUncertain = true
        case .damaged:
            let kept = AccountRegistry.setAside(layout.accountsFile)
            logger.error("the accounts file is damaged; kept as \(kept?.lastPathComponent ?? "it is", privacy: .public)")
            registry = AccountRegistry()
            accountsUncertain = true
        }
        self.registry = registry
        // Certificates trusted in a login that never became an account (the app was quit during it).
        if !accountsUncertain {
            AccountPurge(layout: layout, keychain: keychain, trustStore: http.trustStore)
                .removeUnusedCertificates(remaining: registry.accounts)
        }
        self.backup = BackupModel(settingsFile: layout.backupSettingsFile)
        if let transport = self.backgroundUploads { backup.attachBackgroundUploads(transport) }
        backup.attach(self)
        if let account = registry.activeAccount { activate(account) }
        if accountsUnavailable { waitForAccounts() }
    }

    /// Reads the accounts as soon as the device is unlocked (iPhone, iPad, Vision Pro); a window that comes to the front
    /// tries too (`RootView`).
    private func waitForAccounts() {
        #if !os(macOS)
            protectedDataObserver = NotificationCenter.default.addObserver(
                forName: NSNotification.Name("UIApplicationProtectedDataDidBecomeAvailable"), object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.retryAccounts() }
            }
        #endif
    }

    /// Reads the accounts again after they could not be read, and goes on as at a launch. Returns whether they are known now.
    @discardableResult
    public func retryAccounts() -> Bool {
        guard accountsUnavailable else { return true }
        switch AccountRegistry.read(from: layout.accountsFile) {
        case .unreadable: return false
        case .accounts(let stored):
            registry = stored
            accountsUncertain = false
        case .missing: accountsUncertain = false
        case .damaged: AccountRegistry.setAside(layout.accountsFile)
        }
        accountsUnavailable = false
        logger.notice("the accounts file can be read again: \(self.registry.accounts.count, privacy: .public) accounts")
        if let protectedDataObserver { NotificationCenter.default.removeObserver(protectedDataObserver) }
        protectedDataObserver = nil
        backup.accountsBecameAvailable()
        if let account = registry.activeAccount { activate(account) }
        system.reloadWidgets()
        resumeShareUploads()
        return true
    }

    private func resumeShareUploads() {
        if Bundle.main.bundleURL.pathExtension == "app" { ShareUploads.resumeAbandoned(layout: layout, keychain: keychain) }
    }

    /// The app's HTTP client: certificates the user trusted and the client certificates stored for a host. The share
    /// extension builds its own with the same configuration.
    public nonisolated static func makeHTTPClient(
        layout: StorageLayout = AppPaths.layout, keychain: Keychain = Keychain(),
        configuration: URLSessionConfiguration = HTTPClient.defaultConfiguration()
    ) -> HTTPClient {
        HTTPClient(
            trustStore: TrustStore(directory: layout.certificates),
            clientCredentials: { host in AppModel.clientCredential(host: host, keychain: keychain) }, configuration: configuration)
    }

    /// Creates the background transfer session with the app's trust handling.
    typealias BackgroundUploadsFactory = @MainActor (TrustStore, @escaping ClientCredentialProvider) -> any BackgroundUploading

    /// Where the system suspends the app while there is still something to upload — on iOS — backup uploads go through a
    /// background transfer session. The Mac keeps the app running, and there the app sends everything itself.
    static var systemBackgroundUploads: BackgroundUploadsFactory? {
        #if os(iOS)
            // Only the app: an extension that created a session with the app's identifier would take its uploads away.
            guard let bundle = Bundle.main.bundleIdentifier, Bundle.main.bundleURL.pathExtension == "app" else { return nil }
            return { trustStore, credentials in
                BackgroundUploadSession(identifier: bundle + ".backup", trustStore: trustStore, clientCredentials: credentials)
            }
        #else
            return nil
        #endif
    }

    /// The system launched or woke the app because uploads of a background transfer session have finished
    /// (`application(_:handleEventsForBackgroundURLSession:completionHandler:)`). The reports themselves arrive through
    /// the session; `completion` is called once they are recorded.
    public func handleBackgroundUploadEvents(identifier: String, completion: @escaping @MainActor @Sendable () -> Void) {
        // A share's uploads: the share extension has ended, the app finishes them.
        if ShareUploads.owns(identifier) {
            ShareUploads.takeOver(identifier, completion: completion, layout: layout, keychain: keychain)
            return
        }
        guard let backgroundUploads, backgroundUploads.identifier == identifier else {
            completion()
            return
        }
        backgroundUploads.setEventsCompletion(completion)
    }

    /// Called when an account's data was removed from this device; the app's own target clears what it keeps (the photos
    /// that wait for the Apple Watch, `WatchBridge`).
    public static var accountRemoved: @MainActor (AccountID) -> Void = { _ in }

    public var accounts: [Account] { registry.accounts }
    public var activeAccount: Account? { session?.account }
    public var needsLogin: Bool { registry.accounts.isEmpty && !accountsUnavailable }

    public func loginService() -> LoginService { LoginService(http: http, userAgent: userAgent) }

    private func saveRegistry() {
        do {
            try registry.save(to: layout.accountsFile)
        } catch {
            logger.error("could not save accounts: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Completes a login: verifies the credentials, stores them and activates the account.
    ///
    /// - Parameter askForNotifications: ask for the notification permission now that there is an account to notify about
    ///   (the system only prompts the first time; nothing is asked at first launch).
    /// - Parameter offerBackup: offer backup first when it is not set up yet (`offersBackup`).
    /// - Parameter welcome: play the welcome into the Library when this is the first account (`welcomesFirstLogin`).
    public func addAccount(
        _ credentials: LoginService.Credentials, askForNotifications: Bool = true, offerBackup: Bool = true, welcome: Bool = true
    ) async throws {
        // The organisation's rules (SPEC §5.1.9) are checked again here, whatever way the login came: the app password that
        // was granted for a refused login is revoked.
        if let refusal = managed.loginRefusal(
            serverURL: credentials.serverURL, loginName: credentials.loginName, existing: registry.accounts)
        {
            await loginService().revoke(credentials, at: credentials.serverURL)
            throw refusal
        }
        let status = try await loginService().status(serverURL: credentials.serverURL)
        let provisional = ServerConnection(
            serverURL: credentials.serverURL, userId: credentials.loginName, loginName: credentials.loginName,
            appPassword: credentials.appPassword, userAgent: userAgent)
        let profile = try await AccountAPI(ocs: OCSClient(http: http, connection: provisional)).profile()
        let account = Account(
            serverURL: credentials.serverURL, userId: profile.id, loginName: credentials.loginName,
            displayName: profile.displayname ?? profile.id, serverVersion: status.serverVersion)
        do {
            try keychain.set(credentials.appPassword, for: Keychain.passwordKey(account.id.rawValue))
        } catch {
            // Without the app password the account would be signed out at once: the login fails, and the app password
            // the server granted for it is revoked again.
            logger.error("could not store the app password: \(error.localizedDescription, privacy: .public)")
            await loginService().revoke(credentials, at: credentials.serverURL)
            throw error
        }
        // Without the stored list the login could not be saved with the others.
        retryAccounts()
        let isFirstAccount = registry.accounts.isEmpty
        registry.upsert(account)
        registry.activeAccountID = account.id
        saveRegistry()
        activate(account)
        if welcome && isFirstAccount { welcomesFirstLogin = true }
        let offer = offerBackup && BackupOffer.shouldOffer(backup: backup, defaults: defaults)
        if offer { offersBackup = true }
        system.reloadWidgets()
        if pushEnabled {
            if askForNotifications && offer {
                // Asked when the backup offer is answered: one question at a time.
                asksForNotificationsAfterOffer = true
            } else if askForNotifications {
                Task { await PushNotifications.requestAuthorization() }
            } else if let deviceToken {
                registerForPush(account, deviceToken: deviceToken)
            }
        }
    }

    /// The backup offer after the first login was answered ("Back up" or "Not now"): it is not shown again, and the
    /// notification permission is asked now if the login wanted to.
    public func finishBackupOffer() {
        guard offersBackup else { return }
        offersBackup = false
        defaults.set(true, forKey: BackupOffer.offeredKey)
        if asksForNotificationsAfterOffer {
            asksForNotificationsAfterOffer = false
            Task { await PushNotifications.requestAuthorization() }
        }
    }

    /// The welcome after the first login has played (or was skipped).
    public func finishWelcome() {
        welcomesFirstLogin = false
    }

    public func switchTo(_ id: AccountID) {
        guard let account = registry.accounts.first(where: { $0.id == id }), account.id != session?.account.id else { return }
        registry.activeAccountID = id
        saveRegistry()
        activate(account)
        system.reloadWidgets()
    }

    /// Takes back the trust in certificates of these hosts unless an account uses the host: they were trusted in a login that
    /// was cancelled or ended on another server (SPEC §8).
    public func forgetUnusedTrust(_ hosts: Set<String>) {
        let used = Set(registry.accounts.compactMap(AccountPurge.host(of:)))
        for host in hosts where !used.contains(host.lowercased()) {
            http.trustStore.removeTrust(for: host)
            logger.notice("certificate: trust from an unfinished login removed")
        }
    }

    /// Widgets show the active account's photos; they are rendered again when that, or app lock, changes.
    public func reloadWidgets() { system.reloadWidgets() }

    /// Signs out and removes all local data of an account; revokes its app password on the server.
    public func removeAccount(_ id: AccountID) async {
        guard let account = registry.accounts.first(where: { $0.id == id }) else { return }
        if let password = keychain.string(for: Keychain.passwordKey(id.rawValue)) {
            await Self.signOutOnServer(account: account, appPassword: password, http: http, userAgent: userAgent, keychain: keychain)
        }
        await purge(account)
    }

    /// The server side of a logout, in the only order that works: the push registration is removed while the app password
    /// is still valid, then the app password is revoked.
    static func signOutOnServer(account: Account, appPassword: String, http: HTTPClient, userAgent: String, keychain: Keychain) async {
        await PushNotifications.unregister(account: account, appPassword: appPassword, http: http, userAgent: userAgent, keychain: keychain)
        let connection = ServerConnection(
            serverURL: account.serverURL, userId: account.userId, loginName: account.loginName, appPassword: appPassword,
            userAgent: userAgent)
        try? await AccountAPI(ocs: OCSClient(http: http, connection: connection)).revokeAppPassword()
    }

    /// Removes an account from this device: stops everything that runs for it, waits, then deletes every local trace
    /// (`AccountPurge`). Shared by account removal and remote wipe.
    private func purge(_ account: Account) async {
        let id = account.id
        // Out of the list first: nothing new starts for this account while its work is being stopped.
        registry.remove(id)
        saveRegistry()
        let removed = session?.account.id == id ? session : nil
        if removed != nil { session = nil }
        await backup.accountWillBeRemoved(id)
        for task in Array(retiring.values) { await task.value }
        await removed?.shutdown(closeDatabase: true)
        AccountPurge(layout: layout, keychain: keychain, trustStore: http.trustStore).purge(account, remaining: registry.accounts)
        // Outside the account's files: its notifications, the diagnostics reports that were shared, and the widgets, which
        // would keep showing its photos until their next refresh.
        await system.removeNotifications(id)
        await system.removeSearchIndex(id)
        Diagnostics.removeExports()
        await system.removeCopies(id, registry.accounts.isEmpty)
        if session == nil, let next = registry.activeAccount { activate(next) }
        system.reloadWidgets()
    }

    /// Marks an account as signed out after a confirmed 401 (local data is kept until the account is removed, SPEC §5.1.6).
    func markSignedOut(_ id: AccountID) {
        guard var account = registry.accounts.first(where: { $0.id == id }) else { return }
        account.isSignedOut = true
        registry.upsert(account)
        saveRegistry()
        if session?.account.id == id { session?.account = account }
        logger.notice("account signed out: the server no longer accepts its app password")
        if session?.account.id == id {
            session?.services?.authTelemetry.recordSignedOut(reason: "HTTP 401 (app password rejected)")
        }
        backup.accountSignedOut(id)
    }

    /// Server-requested wipe: delete everything and confirm.
    func wipe(_ id: AccountID, api: AccountAPI) async {
        guard let account = registry.accounts.first(where: { $0.id == id }) else { return }
        // The server no longer accepts the app password, but the push proxy can still be told to forget this device.
        await PushNotifications.unregister(
            account: account, appPassword: api.ocs.connection.appPassword, http: http, userAgent: userAgent, keychain: keychain)
        await purge(account)
        try? await api.confirmRemoteWipe()
    }

    // MARK: Unauthorized (SPEC §5.1.6)

    /// Minimum time between two 401 verifications of the same account.
    static let authVerificationCooldown: TimeInterval = 2

    /// A request of this account was answered with 401: check whether the app password really stopped working, then wipe
    /// (when the server asks for it) or mark the account as signed out.
    ///
    /// Only a confirmed 401 from the profile check signs out; offline, timeout, TLS, maintenance, 429 and 5xx results
    /// leave the credentials and session untouched. When the credentials are valid, the failed sync and queued changes
    /// resume without waiting for the next periodic sync. Concurrent and repeated 401s are coalesced by
    /// `unauthorizedChecks` and the cooldown, so no login or verification loop can start.
    func handleUnauthorized(_ id: AccountID) async {
        let now = Date()
        guard !unauthorizedChecks.contains(id), let account = registry.accounts.first(where: { $0.id == id }), !account.isSignedOut,
            let password = keychain.string(for: Keychain.passwordKey(id.rawValue))
        else { return }
        if let last = lastAuthVerification[id], now.timeIntervalSince(last) < Self.authVerificationCooldown { return }
        let recent = (authVerificationHistory[id] ?? []).filter { now.timeIntervalSince($0) < 60 }
        guard recent.count < 3 else { return }
        authVerificationHistory[id] = recent + [now]
        lastAuthVerification[id] = now
        unauthorizedChecks.insert(id)
        defer { unauthorizedChecks.remove(id) }
        let telemetry = session?.account.id == id ? session?.services?.authTelemetry : nil
        // Recorded only when a verification really starts: a 401 skipped by the cooldown leaves the state unchanged.
        telemetry?.recordChallenge(now: now)
        let connection = ServerConnection(
            serverURL: account.serverURL, userId: account.userId, loginName: account.loginName, appPassword: password,
            userAgent: userAgent)
        let accountAPI = AccountAPI(ocs: OCSClient(http: http, connection: connection))
        do {
            _ = try await accountAPI.profile()
            telemetry?.recordVerification(.verified, now: now)
            if session?.account.id == id { await session?.resumeAfterAuthRecovery() }
        } catch NetworkError.unauthorized {
            telemetry?.recordVerification(.rejected, now: now)
            if (try? await accountAPI.remoteWipeRequested()) == true {
                await wipe(id, api: accountAPI)
            } else {
                markSignedOut(id)
            }
        } catch {
            // A temporary failure is not proof that the app password is invalid: keep it and try again later.
            telemetry?.recordVerification(.temporary(reason: Self.authFailureDescription(error)), now: now)
        }
    }

    /// A privacy-safe category of an auth verification failure (no URLs, server messages or paths).
    static func authFailureDescription(_ error: any Error) -> String {
        guard let error = error as? NetworkError else {
            if error is CancellationError { return "cancelled" }
            if error is DecodingError { return "invalid response" }
            return String(describing: type(of: error))
        }
        switch error {
        case .transport: return "network transport"
        case .offline: return "offline"
        case .timedOut: return "timed out"
        case .cancelled: return "cancelled"
        case .untrustedCertificate, .clientCertificateRequired: return "TLS failure"
        case .redirected: return "redirected"
        case .unauthorized: return "HTTP 401"
        case .forbidden: return "HTTP 403"
        case .notFound: return "HTTP 404"
        case .conflict: return "HTTP 409"
        case .preconditionFailed: return "HTTP 412"
        case .locked: return "HTTP 423"
        case .insufficientStorage: return "HTTP 507"
        case .maintenance: return "maintenance mode"
        case .rateLimited: return "HTTP 429 (rate limited)"
        case .http(let status, _): return "HTTP \(status)"
        case .ocs(let code, _): return "OCS \(code)"
        case .invalidResponse: return "invalid response"
        case .unsupportedServer: return "unsupported server"
        }
    }

    // MARK: Sessions

    /// Opens the database of the account on screen again after it could not be opened; with `rebuilding` a new one takes
    /// its place (`DatabaseRecovery.rebuild`).
    public func retryDatabase(rebuilding: Bool = false) {
        guard let session, session.databaseProblem != nil,
            let account = registry.accounts.first(where: { $0.id == session.account.id })
        else { return }
        activate(account, rebuildingDatabase: rebuilding)
    }

    private func activate(_ account: Account, rebuildingDatabase: Bool = false) {
        retire(session)
        guard let password = keychain.string(for: Keychain.passwordKey(account.id.rawValue)) else {
            logger.error("no password for account")
            var signedOut = account
            signedOut.isSignedOut = true
            let session = SessionModel(app: self, account: signedOut, password: nil)
            // Not a login the server revoked (that is marked on the account): the keychain has none, or can't be read.
            session.isLoginMissing = !account.isSignedOut
            self.session = session
            return
        }
        session = SessionModel(app: self, account: account, password: password, rebuildsDatabase: rebuildingDatabase)
        session?.start()
    }

    /// Stops a session that is being replaced: its tasks are cancelled at once, and it is kept alive until its sync,
    /// outbox worker, uploads and offline downloads have really stopped.
    private func retire(_ old: SessionModel?) {
        guard let old else { return }
        old.stop()
        let key = ObjectIdentifier(old)
        retiring[key] = Task { [weak self] in
            await old.shutdown()
            self?.retiring[key] = nil
        }
    }

    /// Waits until replaced sessions have stopped (tests).
    func waitForRetiredSessions() async {
        for task in Array(retiring.values) { await task.value }
    }

    /// Services for an account that is not the active one (the backup account while another account is shown).
    func makeServices(for account: Account) -> AccountServices? {
        guard !account.isSignedOut, let password = keychain.string(for: Keychain.passwordKey(account.id.rawValue)) else { return nil }
        let id = account.id
        let features =
            AccountServices.loadFeatures(id, layout: layout)
            ?? ServerFeatures(serverVersion: account.serverVersion ?? ServerVersion(major: 0))
        do {
            return try AccountServices(
                account: account, appPassword: password, http: http, features: features, userAgent: userAgent, layout: layout,
                onUnauthorized: { [weak self] in Task { @MainActor in await self?.handleUnauthorized(id) } })
        } catch {
            logger.error("could not open account database: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: Push (SPEC §7.21)

    /// Registers all accounts for push once APNs delivered a device token.
    public func didRegisterForPush(deviceToken: Data) {
        self.deviceToken = deviceToken
        guard pushEnabled else { return }
        for account in registry.accounts where !account.isSignedOut { registerForPush(account, deviceToken: deviceToken) }
    }

    private func registerForPush(_ account: Account, deviceToken: Data) {
        guard let password = keychain.string(for: Keychain.passwordKey(account.id.rawValue)) else { return }
        Task {
            do {
                try await PushNotifications.register(
                    deviceToken: deviceToken, account: account, appPassword: password, http: http, userAgent: userAgent,
                    keychain: keychain)
            } catch {
                logger.error("push registration failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The Notifications switch. Off: every account is unregistered on its server and the push proxy, and the push keys are
    /// deleted. On: asks for permission when needed and registers every account again.
    public func setPushEnabled(_ enabled: Bool) async {
        guard enabled != pushEnabled else { return }
        pushEnabled = enabled
        defaults.set(enabled, forKey: PushNotifications.enabledKey)
        if enabled {
            // With permission the system delivers the device token (again), which registers all accounts.
            let asked = await PushNotifications.requestAuthorization()
            if !asked, let deviceToken { didRegisterForPush(deviceToken: deviceToken) }
        } else {
            for account in registry.accounts {
                guard let password = keychain.string(for: Keychain.passwordKey(account.id.rawValue)) else { continue }
                await PushNotifications.unregister(
                    account: account, appPassword: password, http: http, userAgent: userAgent, keychain: keychain)
            }
        }
    }

    /// Maps a delivered notification to a destination (On this day for the Photos "onthisday" notification).
    public func handleNotification(userInfo: [AnyHashable: Any]) {
        // Nothing opens from a notification in Guest Mode (SPEC §16.8.3).
        if GuestMode.shared.isActive { return }
        // A link with the account (the photo of the day): it opens in that account, or asks to switch.
        if let link = (userInfo[PhotoOfTheDayNotifications.linkKey] as? String).flatMap(URL.init(string:)), open(link) { return }
        if let destination = userInfo[PushNotifications.destinationKey] as? String { requestedDestination = destination }
    }

    /// A silent push (`content-available`): the server withdrew notifications. Removes them from Notification Centre.
    /// Returns false when the push was not one of ours.
    @discardableResult
    public func handleBackgroundPush(subject: String?) async -> Bool {
        guard let subject else { return false }
        return await PushNotifications.handleBackgroundPush(subject: subject, accounts: registry.accounts, keychain: keychain)
    }

    // MARK: Client certificates

    nonisolated static func clientCredential(host: String, keychain: Keychain) -> URLCredential? {
        let host = host.lowercased()
        guard let data = keychain.data(for: Keychain.clientCertificateKey(host)) else { return nil }
        let password = keychain.string(for: Keychain.clientCertificatePasswordKey(host)) ?? ""
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase: password] as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[CFString: Any]])?.first,
            let identity = first[kSecImportItemIdentity].map({ $0 as! SecIdentity })
        else { return nil }
        return URLCredential(identity: identity, certificates: nil, persistence: .forSession)
    }

    /// Imports a PKCS#12 client certificate for a host (mTLS). It is removed with the last account on that host.
    public func importClientCertificate(_ data: Data, password: String, host: String) throws {
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase: password] as CFDictionary, &items)
        guard status == errSecSuccess else { throw Keychain.KeychainError.status(status) }
        try keychain.set(data, for: Keychain.clientCertificateKey(host.lowercased()))
        try keychain.set(password, for: Keychain.clientCertificatePasswordKey(host.lowercased()))
    }
}

/// What removing an account clears outside the app's files: delivered notifications and widget timelines. These are system
/// services an app has only one of, so unit tests use `.none`.
struct SystemTraces: Sendable {
    var removeNotifications: @Sendable (AccountID) async -> Void
    var reloadWidgets: @Sendable () -> Void
    /// Removes the account's albums, people and places from Spotlight (`SpotlightIndexer`).
    var removeSearchIndex: @Sendable (AccountID) async -> Void = { _ in }
    /// Removes photos of the account outside its own directories: temporary files, the Mac's desktop pictures, what waits for
    /// the Apple Watch. The second value: no account is left.
    var removeCopies: @MainActor @Sendable (AccountID, Bool) async -> Void = { _, _ in }
    /// Deletes the log kept on the device (managed `disable_log`).
    var removeLog: @Sendable () async -> Void = {}

    static let none = SystemTraces(removeNotifications: { _ in }, reloadWidgets: {})

    static let live = SystemTraces(
        removeNotifications: { id in
            await PushNotifications.removeDelivered(.removeAllDelivered, account: id)
            await PhotoOfTheDayNotifications.removePending(account: id)
        },
        reloadWidgets: {
            #if canImport(WidgetKit)
                WidgetCenter.shared.reloadAllTimelines()
            #endif
        },
        removeSearchIndex: { id in await SpotlightIndexer.shared.remove(id) },
        removeCopies: { id, isLast in
            TemporaryFiles.removeFiles(of: id)
            #if os(macOS)
                DesktopPictures.shared.accountRemoved(id, isLast: isLast)
            #endif
            AppModel.accountRemoved(id)
        },
        removeLog: { await DiagnosticsLogWriter.shared.removeAll() })
}

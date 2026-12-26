// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import OSLog
import Security

/// Generic-password keychain items of the app (service `com.nextcloud.photos`).
///
/// Uses the data-protection keychain with the app's default access group (shared with its extensions).
/// Unsigned development builds on macOS lack the entitlement; they fall back to the login keychain.
///
/// Items are readable after the first unlock (background uploads and push need them) and never leave the device: they are
/// not in backups or restored to another device (`…ThisDeviceOnly`, SPEC §8).
public struct Keychain: Sendable {
    public let service: String
    /// Items are kept as files in this directory instead of the keychain: unsigned Debug builds on the Mac, and unit
    /// tests (also when they are built in Release). The app's public initializer sets it only in Debug builds.
    let fileStore: DevelopmentSecretStore?
    #if DEBUG
        /// Debug builds of the app use both stores when they can: the active one first, and an item only the other one
        /// has is taken over (copied into the active one). A build signed without the keychain entitlement cannot read
        /// the keychain, but one signed with it reads the files of the same container — so a login made in either build
        /// is found by the other after a store switch. A login in a keychain build also removes a file copy that would
        /// otherwise stay stale. False for the test store (`init(service:fileStore:)`), which never touches the keychain.
        let sharesDevelopmentStore: Bool
    #endif

    public init(service: String = "com.nextcloud.photos") {
        self.service = service
        #if DEBUG
            fileStore = Self.useDevelopmentStore ? DevelopmentSecretStore(directory: DevelopmentSecretStore.defaultDirectory) : nil
            sharesDevelopmentStore = true
        #else
            fileStore = nil
        #endif
    }

    /// A store that never touches the keychain: one file per item in `directory`. For tests only (internal).
    init(service: String, fileStore directory: URL) {
        self.service = service
        self.fileStore = DevelopmentSecretStore(directory: directory)
        #if DEBUG
            sharesDevelopmentStore = false
        #endif
    }

    public enum KeychainError: Error, Equatable, LocalizedError {
        case status(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .status(let status):
                String(
                    localized: "Your login could not be saved in the keychain (error \(String(status))).", bundle: .module,
                    comment: """
                        Shown when a login cannot be completed because the app could not store the app password in the system \
                        keychain. The placeholder is the system's error number (e.g. -34018), not formatted.
                        """)
            }
        }
    }

    func baseQuery(_ key: String, dataProtection: Bool) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
        ]
        if dataProtection { query[kSecUseDataProtectionKeychain] = true }
        return query
    }

    public func set(_ value: String, for key: String) throws {
        try set(Data(value.utf8), for: key)
    }

    public func set(_ data: Data, for key: String) throws {
        if let fileStore {
            try fileStore.set(data, for: "\(service).\(key)")
            // A newer login replaces the keychain item too; otherwise a keychain build would read the old one first.
            removeKeychainCopy(of: key)
            return
        }
        try setInKeychain(data, for: key)
        removeStaleFileCopy(of: key)
    }

    private func setInKeychain(_ data: Data, for key: String) throws {
        let attempts = [true, false]
        for (index, dataProtection) in attempts.enumerated() {
            let query = baseQuery(key, dataProtection: dataProtection)
            SecItemDelete(query as CFDictionary)
            var add = query
            add[kSecValueData] = data
            add[kSecAttrAccessible] = Self.accessibility
            let status = SecItemAdd(add as CFDictionary, nil)
            if try Self.isStored(status, lastAttempt: index == attempts.count - 1) { return }
        }
    }

    /// A login in a keychain build replaces the item in the keychain; a file copy left by a file-store build or taken
    /// over earlier would go stale next to it.
    private func removeStaleFileCopy(of key: String) {
        #if DEBUG
            guard fileStore == nil, sharesDevelopmentStore else { return }
            DevelopmentSecretStore(directory: DevelopmentSecretStore.defaultDirectory).delete("\(service).\(key)")
        #endif
    }

    /// A login or delete in a file-store build replaces the item in the keychain too (best effort: a build without the
    /// entitlement cannot change it). The keychain build reads the keychain first and would otherwise find the old one.
    private func removeKeychainCopy(of key: String) {
        #if DEBUG
            guard fileStore != nil, sharesDevelopmentStore else { return }
            for dataProtection in [true, false] {
                SecItemDelete(baseQuery(key, dataProtection: dataProtection) as CFDictionary)
            }
        #endif
    }

    /// Whether an attempt to add an item stored it; false: try the next keychain. Throws when nothing can store it,
    /// also when the last keychain lacks the entitlement too (an unsigned build): the caller must not go on as if the
    /// secret had been saved — a login would end up "signed out" at once.
    static func isStored(_ status: OSStatus, lastAttempt: Bool) throws -> Bool {
        if status == errSecSuccess { return true }
        if status == errSecMissingEntitlement && !lastAttempt { return false }
        throw KeychainError.status(status)
    }

    public func data(for key: String) -> Data? {
        let name = "\(service).\(key)"
        if let fileStore {
            if let data = fileStore.data(for: name) { return data }
            #if DEBUG
                // A build told to use the file store (`PHOTOS_DEBUG_SECRET_STORE=file`) may still read the keychain.
                if sharesDevelopmentStore, let data = keychainData(for: key) {
                    try? fileStore.set(data, for: name)
                    Self.logger.notice("Secrets: took a missing item over from the keychain")
                    return data
                }
            #endif
            return nil
        }
        if let data = keychainData(for: key) { return data }
        #if DEBUG
            // A login made in a Debug build without the keychain entitlement lives in the container's file store.
            if sharesDevelopmentStore {
                let store = DevelopmentSecretStore(directory: DevelopmentSecretStore.defaultDirectory)
                if let data = store.data(for: name) {
                    try? setInKeychain(data, for: key)
                    Self.logger.notice("Secrets: took a missing item over from the development file store")
                    return data
                }
            }
        #endif
        return nil
    }

    private func keychainData(for key: String) -> Data? {
        for dataProtection in [true, false] {
            var query = baseQuery(key, dataProtection: dataProtection)
            query[kSecReturnData] = true
            query[kSecMatchLimit] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess { return result as? Data }
        }
        return nil
    }

    public func string(for key: String) -> String? {
        data(for: key).flatMap { String(data: $0, encoding: .utf8) }
    }

    public func delete(_ key: String) {
        if let fileStore {
            fileStore.delete("\(service).\(key)")
            removeKeychainCopy(of: key)
            return
        }
        for dataProtection in [true, false] {
            SecItemDelete(baseQuery(key, dataProtection: dataProtection) as CFDictionary)
        }
        removeStaleFileCopy(of: key)
    }

    /// When items can be read: after the first unlock, on this device only.
    static var accessibility: CFString { kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }

    /// Items written by earlier versions could move to another device through a backup: they are switched to this device
    /// only, once.
    public func restrictToThisDevice(defaults: UserDefaults) {
        let key = "keychainItemsThisDeviceOnly"
        guard fileStore == nil, !defaults.bool(forKey: key) else { return }
        // Only the data-protection keychain: on the Mac, touching items of the login keychain (unsigned builds) can make the
        // system ask for the user's password, and accessibility classes are a data-protection keychain feature anyway.
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecUseDataProtectionKeychain: true]
        let status = SecItemUpdate(query as CFDictionary, [kSecAttrAccessible: Self.accessibility] as CFDictionary)
        if [errSecSuccess, errSecItemNotFound, errSecMissingEntitlement].contains(status) { defaults.set(true, forKey: key) }
    }

    // MARK: Conventions

    public static func passwordKey(_ account: String) -> String { "password:\(account)" }
    public static func clientCertificateKey(_ host: String) -> String { "client-certificate:\(host)" }
    public static func clientCertificatePasswordKey(_ host: String) -> String { "client-certificate-password:\(host)" }
    public static func pushPrivateKeyKey(_ account: String) -> String { "push-private-key:\(account)" }
    public static func pushRegistrationKey(_ account: String) -> String { "push-registration:\(account)" }

    /// Every item that belongs to one account alone. Client certificates are per host and handled by `AccountPurge`.
    public static func accountKeys(_ account: String) -> [String] {
        [passwordKey(account), pushPrivateKeyKey(account), pushRegistrationKey(account)]
    }
}

#if DEBUG
    extension Keychain {
        /// Whether Debug builds keep their secrets in the sandbox container instead of the keychain.
        ///
        /// Debug builds are signed without the keychain-access-group entitlement by default (`PHOTOS_DEBUG_ENTITLEMENTS = NO`),
        /// so the keychain answers `errSecMissingEntitlement` (-34018) and every login failed with "could not be saved in the
        /// keychain". That affects unsigned Debug builds on macOS, every Debug build in the iOS simulator and Debug builds
        /// on a device signed without an entitlements file. Those store the app password in a file inside the app's
        /// container instead. A properly signed build (Release, or Debug with `PHOTOS_DEBUG_ENTITLEMENTS = YES`) uses the
        /// real keychain; the probe is run once per process.
        ///
        /// File secrets are only visible inside this app's container: extensions of such an unsigned build cannot read
        /// them. That is fine for development builds, which need the app itself to work.
        /// `PHOTOS_DEBUG_SECRET_STORE=file` forces the file store, e.g. to verify the fallback on a build whose keychain
        /// works or to test without changing signing. Otherwise the keychain probe decides. Both stores are used
        /// together across builds (see `sharesDevelopmentStore`).
        static let logger = Logger(subsystem: "com.nextcloud.photos", category: "keychain")

        static var isForcedDevelopmentStore: Bool {
            ProcessInfo.processInfo.environment["PHOTOS_DEBUG_SECRET_STORE"] == "file"
        }

        /// Whether the development file store is used, from the override and the keychain probe's status.
        static func usesDevelopmentStore(forced: Bool, probeStatus: OSStatus) -> Bool {
            forced || probeStatus == errSecMissingEntitlement
        }

        static let useDevelopmentStore: Bool = {
            let logger = Self.logger
            if Self.isForcedDevelopmentStore {
                logger.notice("Secrets: development file store (forced by PHOTOS_DEBUG_SECRET_STORE=file)")
                return true
            }
            let probe: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword, kSecAttrService: "com.nextcloud.photos.probe", kSecAttrAccount: "probe",
                kSecUseDataProtectionKeychain: true, kSecValueData: Data(), kSecAttrAccessible: accessibility,
            ]
            let status = SecItemAdd(probe as CFDictionary, nil)
            if status == errSecSuccess || status == errSecDuplicateItem {
                SecItemDelete(probe as CFDictionary)
            }
            let useDevelopmentStore = Self.usesDevelopmentStore(forced: false, probeStatus: status)
            if useDevelopmentStore {
                logger.notice(
                    "Secrets: development file store (keychain probe returned \(status, privacy: .public): missing entitlement)")
            } else {
                logger.notice("Secrets: system keychain (probe status \(status, privacy: .public))")
            }
            return useDevelopmentStore
        }()
    }
#endif

/// Secret store of unsigned Debug builds and unit tests (one file per key in a directory).
struct DevelopmentSecretStore: Sendable {
    let directory: URL

    /// In the app's sandbox container.
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "DevelopmentSecrets")
    }

    func file(_ key: String) -> URL {
        directory.appending(path: Data(key.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_"))
    }

    func set(_ data: Data, for key: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file(key), options: .atomic)
    }

    func data(for key: String) -> Data? { try? Data(contentsOf: file(key)) }

    func delete(_ key: String) { try? FileManager.default.removeItem(at: file(key)) }
}

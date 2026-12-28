// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import PhotosModel

/// The list of accounts and the active one, stored as JSON in the App Group.
public struct AccountRegistry: Codable, Sendable, Equatable {
    public var accounts: [Account]
    public var activeAccountID: AccountID?

    public init(accounts: [Account] = [], activeAccountID: AccountID? = nil) {
        self.accounts = accounts
        self.activeAccountID = activeAccountID
    }

    public var activeAccount: Account? {
        accounts.first { $0.id == activeAccountID } ?? accounts.first
    }

    /// What is stored in the accounts file. "There is none" and "it can't be read" are different things: only the first
    /// means that nobody is logged in.
    public enum Stored: Sendable, Equatable {
        case accounts(AccountRegistry)
        /// No file: the app was never logged in.
        case missing
        /// The file is there and the system does not hand it out: the device was not unlocked since it started, or the
        /// disk or the permissions are at fault. It may be readable a moment later and must not be replaced.
        case unreadable
        /// The file can be read and is no list of accounts.
        case damaged
    }

    public static func read(from url: URL = AppPaths.accountsFile) -> Stored {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return .missing
        } catch {
            return .unreadable
        }
        guard let registry = try? JSONDecoder().decode(AccountRegistry.self, from: data) else { return .damaged }
        return .accounts(registry)
    }

    /// The accounts, none when they cannot be read. For the extensions, which only read the file; the app, which also writes
    /// it, uses `read`.
    public static func load(from url: URL = AppPaths.accountsFile) -> AccountRegistry {
        if case .accounts(let registry) = read(from: url) { registry } else { AccountRegistry() }
    }

    private static let setAsidePrefix = "accounts-damaged-"

    /// Removes damaged files that were put aside: they name servers and users, and the last account is being removed.
    static func removeSetAside(next url: URL) {
        let directory = url.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix(setAsidePrefix) { try? FileManager.default.removeItem(at: file) }
    }

    /// Puts a damaged file aside, next to its place, so the next save does not replace it. Returns where it is now.
    @discardableResult
    static func setAside(_ url: URL, now: Date = Date()) -> URL? {
        let name = setAsidePrefix + "\(Int(now.timeIntervalSince1970)).json"
        let target = url.deletingLastPathComponent().appending(path: name)
        do {
            try FileManager.default.moveItem(at: url, to: target)
            return target
        } catch {
            return nil
        }
    }

    /// Writes the list. Refuses to replace a file that is there and cannot be read.
    public func save(to url: URL = AppPaths.accountsFile) throws {
        switch Self.read(from: url) {
        case .accounts, .missing: break
        case .unreadable: throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: url.path(percentEncoded: false)])
        case .damaged:
            guard Self.setAside(url) != nil else { throw CocoaError(.fileReadCorruptFile) }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        #if os(macOS)
            try encoder.encode(self).write(to: url, options: [.atomic])
        #else
            try encoder.encode(self).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #endif
    }

    public mutating func upsert(_ account: Account) {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
    }

    public mutating func remove(_ id: AccountID) {
        accounts.removeAll { $0.id == id }
        if activeAccountID == id { activeAccountID = accounts.first?.id }
    }
}

/// Accounts known to other Nextcloud apps (Files, Talk, Notes) via `group.com.nextcloud.apps` (SPEC §5.1.3).
public enum SharedNextcloudAccounts {
    public struct Entry: Codable, Sendable, Hashable {
        public var url: String
        public var user: String
        public var name: String?
    }

    public static let group = "group.com.nextcloud.apps"

    /// Server/user pairs only; never passwords.
    public static func load() -> [Entry] {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return [] }
        let file = container.appending(path: "Library/Application Support/NextcloudAccounts/accounts.json")
        guard let data = try? Data(contentsOf: file),
            let root = try? JSONDecoder().decode([String: [String: [Entry]]].self, from: data)
        else { return [] }
        var seen = Set<String>()
        return (root["apps"] ?? [:]).values.flatMap { $0 }.filter { seen.insert("\($0.user)@\($0.url)").inserted }
    }
}

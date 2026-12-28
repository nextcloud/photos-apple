// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import OSLog
import Observation
import PhotosDomain
import PhotosNetworking
import PhotosStore

/// "My Photos" and "All Photos" of an account (SPEC §23): which one the Library shows, what belongs to each, and whether
/// there is a difference between them.
///
/// Changing the view changes a local query and nothing else: both views are the same index, thumbnails and tiles.
@MainActor
@Observable
public final class LibraryScopeModel {
    /// The view or what belongs to it changed, and the account's database has it: widgets, the watch and other places
    /// outside the app's windows follow. The object is the account's id (`String`).
    public nonisolated static let didChange = Notification.Name("com.nextcloud.photos.libraryScopeDidChange")

    public private(set) var settings: LibraryScopeSettings
    /// Folders of the account are being read into the index or taken out of it.
    public private(set) var working = false
    public internal(set) var error: String?
    /// The index has photos that are not on the user's own storage.
    private var hasMountedPhotos: Bool
    @ObservationIgnored private let synced: LibraryScopeSync
    @ObservationIgnored let services: AccountServices
    @ObservationIgnored let partners: PartnerTimelineModel
    @ObservationIgnored let logger = Logger(subsystem: "com.nextcloud.photos", category: "scope")

    init(services: AccountServices, partners: PartnerTimelineModel) {
        self.services = services
        self.partners = partners
        settings = LibraryScopeSettings.load(services.database)
        hasMountedPhotos = LibraryScopeFilter.hasMountedPhotos(services.database)
        synced = LibraryScopeSync(store: services.syncedSettings.store(.settings))
        readMissingFolders()
        partners.onChange = { [weak self] in
            self?.libraryChanged()
            Self.announce(services.account.id.rawValue)
        }
    }

    // MARK: The view

    /// The view shown on this device, in the Library and everything built from it.
    public var scope: LibraryScope {
        get { settings.selected }
        set {
            guard newValue != settings.selected else { return }
            settings.selected = newValue
            LibraryScopeSettings.update(services.database) {
                $0.selected = newValue
            } completion: { [logger, account] error in
                if let error { logger.error("view not stored: \(error.localizedDescription, privacy: .public)") }
                Task { @MainActor in Self.announce(account) }
            }
        }
    }

    /// The filter of the view shown.
    public var filter: LibraryScopeFilter { filter(for: settings.selected) }

    /// The filter of one of the views, whichever is shown.
    public func filter(for scope: LibraryScope) -> LibraryScopeFilter {
        settings.filter(for: scope, partnerFolders: partners.settings.included.map(\.path))
    }

    /// Whether the views can differ, so that a choice between them means something.
    public var offersSwitch: Bool { !settings.personalFolders.isEmpty || partners.hasPartners || hasMountedPhotos }

    /// After a sync: the first photo of another storage may have arrived, or the last one left.
    func libraryChanged() {
        let services = services
        Task { [weak self] in
            let mounted = await Task.detached(priority: .utility) { LibraryScopeFilter.hasMountedPhotos(services.database) }.value
            guard let self, self.hasMountedPhotos != mounted else { return }
            self.hasMountedPhotos = mounted
        }
    }

    // MARK: What belongs to it

    /// The folders of "My Photos"; empty: everything on the user's own storage.
    public var personalFolders: [String] { settings.personalFolders }

    /// The personal folders the server did not have at the last sync: deleted or renamed there. "My Photos" says so instead
    /// of just being empty.
    public private(set) var missingFolders: [String] = []

    /// Chooses the folders of "My Photos". Photos of a folder the index does not have yet are read at once (that folder
    /// only); those of a folder nobody needs any more leave it.
    public func setPersonalFolders(_ folders: [String]) async {
        guard await applyPersonalFolders(folders) else { return }
        await synced.publish(settings)
    }

    /// Whether "All Photos" has every folder shared with the user, also the ones shared later.
    public var includesAllShared: Bool { settings.includesAllShared }

    public func setIncludesAllShared(_ on: Bool) async {
        guard await applyIncludesAllShared(on) else { return }
        await synced.publish(settings)
    }

    /// Returns whether it was a change.
    private func applyPersonalFolders(_ folders: [String]) async -> Bool {
        var updated = settings
        updated.setPersonalFolders(folders)
        guard updated.personalFolders != settings.personalFolders else { return false }
        settings.setPersonalFolders(folders)
        working = true
        do {
            try await services.sync.setPersonalFolders(updated.personalFolders)
            error = nil
        } catch {
            // The choice is stored; the next sync reads what is missing.
            logger.error("personal folders: \(error.localizedDescription, privacy: .public)")
            self.error = error.localizedDescription
        }
        working = false
        readMissingFolders()
        libraryChanged()
        Self.announce(account)
        return true
    }

    private func applyIncludesAllShared(_ on: Bool) async -> Bool {
        guard on != settings.includesAllShared else { return false }
        settings.includesAllShared = on
        do {
            try await LibraryScopeSettings.update(services.database) { $0.includesAllShared = on }
        } catch {
            logger.error("shared folders: \(error.localizedDescription, privacy: .public)")
        }
        await partners.updateReceived(includesAll: on)
        return true
    }

    // MARK: After a sync

    /// Follows what other devices chose, what was shared with the user since, and what is gone. Called after every sync.
    func afterSync() async {
        if let remote = synced.takeOver(current: settings) {
            _ = await applyPersonalFolders(remote.personalFolders)
            _ = await applyIncludesAllShared(remote.includesAllShared)
        }
        // New shares come, ended ones go.
        if settings.includesAllShared { await partners.updateReceived(includesAll: true) }
        readMissingFolders()
    }

    /// Before the synced settings are exchanged: what this device chose before they were.
    func prepareSync() async { await synced.publishUnsynced(settings) }

    private func readMissingFolders() {
        let missing = Set((try? SyncEngine.missingFolders(services.database)) ?? [])
        let personal = settings.personalFolders.filter(missing.contains)
        if personal != missingFolders { missingFolders = personal }
    }

    private var account: String { services.account.id.rawValue }

    private static func announce(_ account: String) { NotificationCenter.default.post(name: didChange, object: account) }
}

/// The folders of "My Photos" and the switch for shared folders in the account's `settings.json` (SPEC §22.5): the same on
/// all devices of the user. Which view is shown is not sent.
@MainActor
struct LibraryScopeSync {
    static let foldersKey = "library.personalFolders"
    static let sharedKey = "library.includesAllShared"

    let store: SyncedSettingsStore
    var isEnabled: () -> Bool = { SyncedDefaults.isEnabled() }

    func publish(_ settings: LibraryScopeSettings) async {
        guard isEnabled() else { return }
        await store.set(encoding: settings.personalFolders, for: Self.foldersKey)
        await store.set(encoding: settings.includesAllShared, for: Self.sharedKey)
    }

    /// The first device that has a choice sends it; what the account knows already wins.
    func publishUnsynced(_ settings: LibraryScopeSettings) async {
        guard isEnabled() else { return }
        let entries = store.snapshot().entries
        if entries[Self.foldersKey] == nil, !settings.personalFolders.isEmpty {
            await store.set(encoding: settings.personalFolders, for: Self.foldersKey)
        }
        if entries[Self.sharedKey] == nil, settings.includesAllShared {
            await store.set(encoding: settings.includesAllShared, for: Self.sharedKey)
        }
    }

    /// The account's choice when it is not the one of this device.
    func takeOver(current: LibraryScopeSettings) -> LibraryScopeSettings? {
        guard isEnabled() else { return nil }
        let document = store.snapshot()
        var updated = current
        if let folders = document.value(Self.foldersKey, as: [String].self) { updated.setPersonalFolders(folders) }
        if let shared = document.value(Self.sharedKey, as: Bool.self) { updated.includesAllShared = shared }
        return updated == current ? nil : updated
    }
}

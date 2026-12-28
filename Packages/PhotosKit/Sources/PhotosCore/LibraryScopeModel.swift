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
    public private(set) var error: String?
    /// The index has photos that are not on the user's own storage.
    private var hasMountedPhotos: Bool
    @ObservationIgnored let services: AccountServices
    @ObservationIgnored let partners: PartnerTimelineModel
    @ObservationIgnored let logger = Logger(subsystem: "com.nextcloud.photos", category: "scope")

    init(services: AccountServices, partners: PartnerTimelineModel) {
        self.services = services
        self.partners = partners
        settings = LibraryScopeSettings.load(services.database)
        hasMountedPhotos = LibraryScopeFilter.hasMountedPhotos(services.database)
    }

    // MARK: The view

    /// The view shown on this device, in the Library and everything built from it.
    public var scope: LibraryScope {
        get { settings.selected }
        set {
            guard newValue != settings.selected else { return }
            settings.selected = newValue
            save()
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

    /// Chooses the folders of "My Photos". Photos of a folder the index does not have yet are read at once (that folder
    /// only); those of a folder nobody needs any more leave it.
    public func setPersonalFolders(_ folders: [String]) async {
        let updated = LibraryScopeSettings(
            selected: settings.selected, personalFolders: folders, includesAllShared: settings.includesAllShared)
        guard updated != settings else { return }
        settings = updated
        save()
    }

    /// Whether "All Photos" has every folder shared with the user, also the ones shared later.
    public var includesAllShared: Bool { settings.includesAllShared }

    public func setIncludesAllShared(_ on: Bool) async {
        guard on != settings.includesAllShared else { return }
        settings.includesAllShared = on
        save()
    }

    // MARK: Saving

    /// Writes the settings in the order they were changed, without waiting for a sync that holds the database.
    private func save() {
        let settings = settings
        let account = services.account.id.rawValue
        settings.save(services.database) { [logger] error in
            if let error { logger.error("library scope not stored: \(error.localizedDescription, privacy: .public)") }
            Task { @MainActor in NotificationCenter.default.post(name: Self.didChange, object: account) }
        }
    }
}

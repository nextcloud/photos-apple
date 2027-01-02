// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosCore
import PhotosDomain
import PhotosMedia
import PhotosModel
import PhotosStore
import SwiftUI
import TipKit

/// Timeline views: All media, Photos, Videos, Favorites (SPEC §7.1).
struct TimelineScreen: View {
    let filter: MediaFilter
    @Environment(SessionModel.self) private var session
    @State private var feed = GridFeed()
    @AppStorage("gridColumns") private var columns = GridColumns.default
    @State private var mediaKind: MediaFilter
    @AppStorage(TimelineDisplay.stackCopiesKey) private var stackCopies = true
    @AppStorage(TimelineDisplay.showsMemoriesKey) private var showsMemories = true
    /// Photos are being selected: the memories strip makes room for the grid.
    @State private var gridSelection = GridSelectionState()
    @State private var memories: [Memory] = []
    /// "Show in library" from elsewhere: the Library scrolls to the photo and highlights it.
    @Environment(\.timelineReveal) private var reveal
    /// Picks, rejected, star ratings… (SPEC §15.2).
    @State private var cullingFilter: CullingFilter = .all
    @State private var deleteRejected: DeleteRejectedConfirmation?
    @State private var nothingRejected = false
    /// Not `@Environment(\.undoManager)`: on iPad that rendered the timeline again each time the sidebar hosted it, an
    /// endless loop (see `UndoManagerBox`).
    @State private var undoBox = UndoManagerBox()
    private var undoManager: UndoManager? { undoBox.manager }
    /// Years, months, days or all photos (SPEC §15.5).
    @State private var zoom = LibraryZoomModel()
    /// The tab bar's accessory host of the zoom picker, where the tab bar is at the bottom (iPhone).
    @Environment(\.libraryZoomChrome) private var zoomChrome
    /// Moments: titles on the day headers (SPEC §16.1).
    @AppStorage(TimelineDisplay.showsMomentsKey) private var showsMoments = true
    @State private var moments = LibraryMomentsModel()
    @State private var openedMoment: Memory?
    /// Choosing the folders of "My Photos" (SPEC §23).
    @State private var choosesFolders = false
    @State private var position = LibraryScopePosition()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    /// The photo at the top of the Library, for Handoff (SPEC §22.2).
    @State private var handoffTop: FileID?
    /// The tip that is due, under the newest photos (above the memories on the Mac; SPEC §22.2).
    @State private var tips = LibraryTips.makeGroup()

    /// A tip is due and the Library is shown as a whole (not filtered, not while selecting).
    var showsTip: Bool {
        filter == .all && !gridSelection.isSelecting && tips.currentTip != nil
    }

    /// Mac: the memories strip is above the whole library, not above a filtered one (SPEC TL-3), and not while selecting.
    /// Elsewhere the memories lead the Collections tab (or are a row of the sidebar): the Library opens at its newest
    /// photos, and what stands above the oldest ones is not seen.
    var showsMemoriesStrip: Bool {
        Self.hasMemoriesStrip && filter == .all && mediaKind == .all && cullingFilter == .all && showsMemories
            && !gridSelection.isSelecting
    }

    static var hasMemoriesStrip: Bool {
        #if os(macOS)
            true
        #else
            false
        #endif
    }

    /// Moment titles are on the day headers of the whole library, not of a filtered one.
    var showsMomentHeaders: Bool {
        filter == .all && mediaKind == .all && cullingFilter == .all && showsMoments
    }

    var momentsKey: LibraryMomentsModel.LoadKey {
        LibraryMomentsModel.LoadKey(
            memories: MemoriesStrip.loadKey(revision: session.libraryRevision, isShown: true),
            excluded: session.excludedFolders, scope: session.libraryFilter, isOn: filter == .all && showsMoments)
    }

    /// What the grid observes: the media kind, whether copies of a photo are stacked and which view is
    /// shown, "My Photos" or "All Photos" (SPEC §23).
    struct Query: Hashable {
        var kind: MediaFilter
        var stacksCopies: Bool
        var scope: LibraryScopeFilter = .all
        var culling: CullingFilter = .all
        /// The device's photos that are not backed up stand in it (SPEC §21.1).
        var showsDevice = false
    }

    var query: Query {
        Query(
            kind: mediaKind, stacksCopies: stackCopies, scope: session.libraryFilter, culling: cullingFilter,
            showsDevice: cullingFilter == .all && session.backup.deviceLayer.showsInLibrary(of: session.account.id))
    }

    /// While the first sync runs, the whole library's shape from the server's month counts (extended Photos API): the
    /// grid and its year index reach back to the oldest photo before it is loaded. Only for the unfiltered library,
    /// which is what the counts are of. Stock servers have no counts: the grid shows what is loaded.
    var skeleton: TimelineSkeleton? {
        guard mediaKind == .all, cullingFilter == .all, session.libraryLoad == .firstSync else { return nil }
        return session.initialSyncSkeleton
    }

    /// The media kind the Library opens with (Photos, Videos and Favorites from links, menus and old sidebar rows; SPEC
    /// §19.2): the Library itself, filtered, with the filter shown and clearable.
    let initialKind: MediaFilter

    /// `filter` is a timeline of its own (only those photos, with its own title); `initialKind` is the Library opened with
    /// that filter set in its filter menu.
    init(filter: MediaFilter = .all, initialKind: MediaFilter = .all) {
        self.filter = filter
        let kind: MediaFilter = filter == .all ? (Self.debugKind ?? initialKind) : filter
        self.initialKind = kind
        _mediaKind = State(initialValue: kind)
    }

    /// Debug builds: `PHOTOS_DEBUG_LIBRARY_KIND=favorites` (photos, videos) opens the Library with that filter
    /// (screenshots, UI tests).
    static var debugKind: MediaFilter? {
        #if DEBUG
            switch ProcessInfo.processInfo.environment["PHOTOS_DEBUG_LIBRARY_KIND"] {
            case "photos": return .photos
            case "videos": return .videos
            case "favorites": return .favorites
            default: return nil
            }
        #else
            return nil
        #endif
    }

    var title: String {
        switch filter {
        case .photos: String(localized: "Photos", bundle: .module)
        case .videos: String(localized: "Videos", bundle: .module)
        case .favorites: String(localized: "Favorites", bundle: .module)
        // Which of the two views it is, where they can differ (SPEC §23).
        default:
            if let scope = session.libraryScope, scope.offersSwitch {
                LibraryScopeWording.title(scope.scope)
            } else {
                String(localized: "Library", bundle: .module)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
                filterChips
                if filter == .all && !gridSelection.isSelecting { LibraryNotices(tips: showsTip ? tips : nil) }
                if showsMemoriesStrip && !memories.isEmpty {
                    MemoriesStrip(memories: memories)
                }
            #endif
            grid
                .libraryZoomLevels(zoom, feed: feed, isSelecting: gridSelection.isSelecting)
        }
        #if !os(macOS)
            // Under the title, floating over the photos like the zoom picker at the bottom (SPEC §19.2). Not a
            // `safeAreaBar`: there the chips were laid out but not drawn (iOS 27.2 simulator).
            .overlay(alignment: .top) { filterChips }
        #endif
        .animation(reduceMotion ? nil : .snappy, value: filtersShown)
        // Photos, Videos or Favorites asked for again while the Library is shown (a link, a menu command).
        .onChange(of: initialKind) { _, kind in
            if filter == .all { mediaKind = kind }
        }
        .readsUndoManager(into: undoBox)
        .task(
            id: MemoriesStrip.loadKey(
                revision: session.libraryRevision, isShown: Self.hasMemoriesStrip && filter == .all && showsMemories,
                scope: session.libraryFilter)
        ) {
            guard Self.hasMemoriesStrip, filter == .all, showsMemories, let services = session.services,
                let library = session.scopedLibrary
            else { return }
            if let loaded = await MemoriesStrip.load(services, library: library) { memories = loaded }
        }
        // What the tips' rules read: also while none is due yet.
        .task(id: session.account.id) {
            if filter == .all { await LibraryTips.updateFacts(session) }
        }
        .task(id: momentsKey) {
            guard momentsKey.isOn, let services = session.services, let library = session.scopedLibrary else {
                moments.clear()
                return
            }
            let hidden = session.hiddenPeopleFile.map { HiddenPeople.load(from: $0).names } ?? []
            await moments.load(services, library: library, excludedFolders: momentsKey.excluded, hiddenPeople: hidden)
        }
        .onChange(of: showsMomentHeaders ? moments.headers : .none, initial: true) { _, headers in
            zoom.moments = headers
        }
        .navigationDestination(item: $openedMoment) { memory in MemoryScreen(memory: memory) }
        // Where the user is in the Library continues on another device (SPEC §22.2). The grid has no scroll callback
        // that reaches here: its top photo is read every two seconds while the window is active.
        .handoff(handoffLink)
        .task(id: filter == .all && scenePhase == .active) {
            guard filter == .all, scenePhase == .active else { return }
            while !Task.isCancelled {
                if let top = zoom.gridTopItem(), top != handoffTop { handoffTop = top }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onPreferenceChange(GridSelectionState.Key.self) { state in
            gridSelection = state
        }
        .task(id: query) { observe() }
        // The two views of the Library (SPEC §23): the choice at the title; the place in time stays when it is switched.
        .libraryScopeTitleMenu(isShown: filter == .all && !gridSelection.isSelecting, choosesFolders: $choosesFolders)
        .libraryScopeSubtitle(session, isShown: filter != .all)
        .onChange(of: session.libraryFilter) { _, _ in
            position.leave(top: zoom.gridTopItem(), isAtNewest: zoom.gridAtBottom(), model: feed.model)
        }
        .onChange(of: feed.update.revision) { _, _ in
            if let photo = position.arrive(in: feed.model) { zoom.gridPlacement = GridPlacement(fileId: photo, fraction: 0) }
        }
        .onAppear {
            LaunchMetrics.shared.reached(.timelineVisible)
            seedFromLaunchPrefetch()
            zoom.setGridStep = { [columns = $columns] step in columns.wrappedValue = step }
            zoom.openMoment = { [moments, opened = $openedMoment] id in opened.wrappedValue = moments.memory(id) }
            zoomChrome?.model = zoom
            zoomChrome?.gridStep = columns
            zoomChrome?.showsPicker = showsZoomPicker
            zoomChrome?.isSelecting = gridSelection.isSelecting
        }
        .onDisappear {
            if zoomChrome?.model === zoom {
                zoomChrome?.model = nil
                zoomChrome?.showsPicker = false
                zoomChrome?.isSelecting = false
            }
        }
        .onChange(of: showsZoomPicker, initial: true) { _, shown in zoomChrome?.showsPicker = shown }
        .onChange(of: gridSelection.isSelecting) { _, selecting in zoomChrome?.isSelecting = selecting }
        .onChange(of: columns, initial: true) { _, step in zoomChrome?.gridStep = step }
        .onChange(of: skeleton, initial: true) { _, skeleton in feed.setSkeleton(skeleton) }
        // The photo is looked for among all media (the iPhone's picker may show only videos or favourites).
        .onChange(of: reveal?.pending, initial: true) { _, pending in
            if filter == .all, pending != nil { mediaKind = .all }
        }
        .dropDestination(for: URL.self) { urls, _ in
            session.transfers.upload(urls.map { UploadSource(file: $0, isTemporary: false) })
            return !urls.isEmpty
        }
        // File ▸ Import from iPhone or iPad (Continuity Camera, Mac; SPEC §16.5.3): into the upload folder.
        .continuityCameraImport()
        // Pull to refresh reconciles only when the last walk through the library is a while ago ("Sync now" always does).
        .refreshable { await session.syncNow(reconcile: .refresh) }
        .confirmationDialog(
            deleteRejected?.title ?? "", isPresented: Binding(get: { deleteRejected != nil }, set: { if !$0 { deleteRejected = nil } }),
            titleVisibility: .visible
        ) {
            Button(String(localized: "Delete", bundle: .module), role: .destructive) {
                if let items = deleteRejected?.items {
                    let undoManager = undoManager
                    Task { await session.perform(.delete(items), undoManager: undoManager) }
                }
            }
        } message: {
            Text(
                session.features.has(.trashbin)
                    ? String(localized: "The items are moved to Recently deleted, where they can be restored.", bundle: .module)
                    : String(localized: "The trash bin is disabled on your server: deleted items cannot be restored.", bundle: .module))
        }
        .alert(DeleteRejectedConfirmation.nothingTitle, isPresented: $nothingRejected) {
        } message: {
            Text(DeleteRejectedConfirmation.nothingMessage)
        }
    }

    /// "Delete Rejected…": every rejected photo of the library (own or with delete permission), after a confirmation.
    func requestDeleteRejected() {
        let items = session.rejectedItems().filter(\.permissions.canDelete)
        if items.isEmpty {
            nothingRejected = true
        } else {
            deleteRejected = DeleteRejectedConfirmation(items: items)
        }
    }

    var grid: some View {
        MediaGridScreen(
            feed: feed,
            title: title,
            showsHeaders: true,
            emptyTitle: emptyTitle,
            emptyMessage: emptyMessage,
            columns: $columns,
            waitsForFirstSync: true,
            emptyAction: emptyAction,
            reveal: filter == .all ? reveal : nil,
            isLibrary: filter == .all,
            deleteRejected: session.features.has(.systemtags) ? { requestDeleteRejected() } : nil,
            moments: showsMomentHeaders ? moments.headers : .none,
            openMoment: { id in openedMoment = moments.memory(id) },
            newestNotice: newestNotice,
            trailingItem: accountButton
        ) {
            // While something runs: uploads, a card import, photos open in other apps (SPEC §19.2).
            TransfersIndicator()
            PhotographerStatusItems()
            #if os(macOS)
                // Mac: "12 not backed up" while something is (SPEC §21.1); the other platforms have it in the account
                // menu. Only here: an empty view among the toolbar items changed how iOS built the Library's toolbar,
                // and the accessibility audit found an element without a description over the grid.
                if filter == .all { BackupSummaryToolbarItem() }
            #endif
            // One filter menu on every platform (SPEC §19.2); a timeline of its own (Photos, Videos, Favorites) has none.
            if filter == .all {
                LibraryFilterMenu(
                    kind: $mediaKind, culling: $cullingFilter, offersCulling: session.features.has(.systemtags)
                ) { requestDeleteRejected() }
            }
            #if os(macOS)
                // Mac: Years, Months, Days, All Photos, as in Apple Photos' toolbar (SPEC §15.5). The one zoom control:
                // the grid's own steps are ⌘+ and ⌘−, View ▸ Zoom In/Out and a pinch (SPEC §19.2).
                LibraryZoomPicker(model: zoom, gridStep: columns)
            #endif
        }
    }

    /// The active filters under the title, each clearing itself (only the Library has them).
    @ViewBuilder var filterChips: some View {
        if filter == .all && !gridSelection.isSelecting {
            LibraryFilterChips(kind: $mediaKind, culling: $cullingFilter)
        }
    }

    /// What the chips' animation follows.
    var filtersShown: LibraryFilters {
        LibraryFilters(kind: mediaKind, culling: cullingFilter)
    }

    /// The account button (avatar) with Settings, account switching and Upload, after Select; the Library's own, not a
    /// timeline's (iPhone, iPad, Vision Pro; SPEC §19.2).
    var accountButton: AnyView? {
        #if os(macOS)
            return nil
        #else
            return filter == .all ? AnyView(AccountMenuButton()) : nil
        #endif
    }

    /// Under the newest photos, where the Library opens: what stood above its oldest photo was never seen. The Mac has
    /// them above its grid.
    var newestNotice: AnyView? {
        #if os(macOS)
            return nil
        #else
            guard filter == .all, mediaKind == .all, cullingFilter == .all else { return nil }
            return AnyView(LibraryNotices(tips: showsTip ? tips : nil))
        #endif
    }

    var handoffLink: DeepLink {
        switch filter {
        case .all: handoffTop.map { DeepLink.library(at: $0) } ?? .destination(AppDestination.library.rawValue)
        case .favorites: .destination(AppDestination.favorites.rawValue)
        case .photos: .destination(AppDestination.photos.rawValue)
        case .videos: .destination(AppDestination.videos.rawValue)
        default: .destination(AppDestination.library.rawValue)
        }
    }

    /// At launch: the Library's first items and its memories, read while the window was built
    /// (`LibraryLaunchPrefetch`), so that the first frame shows them instead of waiting for `observe()` and the strip's
    /// `.task`, which run only after it.
    func seedFromLaunchPrefetch() {
        guard filter == .all else { return }
        let prefetch = LibraryLaunchPrefetch.shared
        if mediaKind == .all, cullingFilter == .all, skeleton == nil, !feed.loaded {
            let key = LibraryLaunchPrefetch.Key(
                account: session.account.id.rawValue, excludedFolders: session.excludedFolders, stacksCopies: stackCopies,
                scope: session.libraryFilter)
            if let model = prefetch.take(key) { feed.seed(model) }
        }
        if Self.hasMemoriesStrip, showsMemories, memories.isEmpty,
            let cards = prefetch.takeMemories(account: session.account.id.rawValue, scope: session.libraryFilter)
        {
            memories = cards
        }
    }

    /// The zoom picker is on screen: the grid has tiles and nothing is being selected (SPEC §17.5).
    var showsZoomPicker: Bool { !gridSelection.isSelecting && feed.model.hasTiles }

    func observe() {
        guard let services = session.services, let library = session.scopedLibrary else { return }
        let excluded = session.excludedFolders
        let kind = mediaKind
        let culling = cullingFilter
        let evidence = SimilarIndexing.isEnabled() ? StoredBurstEvidence(database: services.database) : nil
        // The device's photos that are not on the server yet are merged in by capture time (SPEC §21.1), before the
        // stacks are made: a burst of device photos stacks like the server's. That layer still works on detailed items,
        // so it keeps the detailed feed; the server timeline uses lightweight rows and per-tile details.
        if self.query.showsDevice {
            // Coalesced: a running sync commits page after page; a single change still arrives at once.
            let query: @Sendable () -> GridStream = {
                library.observeGrid(kind, excludedFolders: excluded, culling: culling, coalescing: .milliseconds(300))
            }
            let timeline = DeviceLibraryTimeline.merged(query, layer: session.backup.deviceLayer, kind: kind)
            feed.observe(stackCopies ? TimelineStacking.stacked(timeline, evidence: evidence) : timeline, flat: false)
        } else {
            feed.observeTimeline(
                library, filter: kind, excludedFolders: excluded, culling: culling, stacksCopies: stackCopies, evidence: evidence)
        }
    }

    var emptyTitle: String {
        // While the first sync runs the grid shows a skeleton; these are for a library that could not be loaded.
        switch session.libraryLoad {
        case .offline: return String(localized: "You're offline", bundle: .module)
        case .failed: return String(localized: "Couldn't load your library", bundle: .module)
        default: break
        }
        if cullingFilter != .all {
            return String(localized: "No matching photos", bundle: .module, comment: "Library filtered by rating or flag: nothing matches.")
        }
        if let emptyMine { return emptyMine.title }
        switch mediaKind {
        case .favorites: return String(localized: "No favorites yet", bundle: .module)
        case .videos: return String(localized: "No videos", bundle: .module)
        default: return String(localized: "No photos yet", bundle: .module)
        }
    }

    var emptyMessage: String {
        switch session.libraryLoad {
        case .offline:
            return String(localized: "Your library is loaded as soon as the server can be reached.", bundle: .module)
        case .failed(let message): return message
        default: break
        }
        if cullingFilter != .all {
            return String(
                localized: "No photos match “\(CullingWording.filterTitle(cullingFilter))”.", bundle: .module,
                comment: "Library filtered by rating or flag: nothing matches. The placeholder is the filter, e.g. Picks.")
        }
        if let emptyMine { return emptyMine.message }
        let folders = session.features.userConfig.photosSourceFolders.joined(separator: ", ")
        return String(localized: "Photos and videos in \(folders) on your Nextcloud appear here.", bundle: .module)
    }

    /// "My Photos" is empty: which folders it is made of, and whether they are gone (SPEC §23).
    var emptyMine: EmptyMyPhotos? {
        guard mediaKind == .all, cullingFilter == .all, let model = session.libraryScope, model.offersSwitch, model.scope == .mine
        else { return nil }
        return EmptyMyPhotos(folders: model.personalFolders, missing: model.missingFolders, reading: model.working)
    }

    /// Nothing in "My Photos": the other view, and the folders it is made of.
    var emptyAction: GridEmptyAction? {
        switch session.libraryLoad {
        // The library itself is not there yet: only the sync helps.
        case .offline, .failed: return nil
        case .loaded, .firstSync: break
        }
        guard let model = session.libraryScope, model.offersSwitch, model.scope == .mine else { return nil }
        let chooses = GridEmptyAction(title: Self.chooseFolderTitle) { choosesFolders = true }
        return GridEmptyAction(title: LibraryScopeWording.showAllTitle, others: filter == .all ? [chooses] : []) { model.scope = .all }
    }

    static var chooseFolderTitle: String {
        PlatformWording.title(
            mac: LocalizedStringResource("Choose Folder…", bundle: .module),
            other: LocalizedStringResource("Choose folder…", bundle: .module))
    }
}

// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import Observation
import PhotosDomain
import PhotosMedia
import PhotosModel
import PhotosStore
import Synchronization

#if canImport(UIKit)
    import UIKit
#endif

typealias GridStream = AsyncThrowingStream<[GridMedia], any Error>
typealias TimelineGridStream = AsyncThrowingStream<[TimelineRow], any Error>

/// Observes a grid query from the store and turns it into the model the grid shows.
///
/// The model (sections, index by id, what changed) is built off the main actor. Updates that arrive while one is
/// being built are coalesced: during the first sync the query fires once per 1000-item page, and only the newest
/// result is worth building.
///
/// The Library's timeline uses lightweight `TimelineRow` values (`observeTimeline`) and never keeps a full-library
/// `GridMedia` collection. Tile details are read in batches for the viewport (and nearby prefetched tiles) from
/// `LibraryStore.gridMedia(_:)` and stay in a bounded LRU cache. Detailed feeds for albums and the other screens keep
/// their `GridMedia` array as before.
@MainActor
@Observable
final class GridFeed {
    /// A model with the change that leads to it from the one before (`revision - 1`).
    struct Update: Sendable {
        var model = GridModel.empty
        var revision = 0
        var change = GridModel.Change.none
    }

    private(set) var update = Update()
    private(set) var loaded = false
    /// Tiles whose details were loaded or evicted; views that resolve summary photos can observe this.
    private(set) var detailsRevision = 0

    var model: GridModel { update.model }
    /// Detailed items (detailed feeds only; empty for the Library's lightweight timeline).
    var items: [GridMedia] { update.model.items }
    var isEmpty: Bool { update.model.isEmpty }
    var count: Int { update.model.count }

    /// Lists up to this size are sectioned right away; it takes well under a millisecond.
    static let inlineLimit = 2000
    /// Pause after an update before the next one is built, so a burst becomes a few updates.
    static let coalesceInterval = Duration.milliseconds(250)
    /// Maximum detailed `GridMedia` objects kept for the Library's visible and prefetched tiles.
    static let detailCacheLimit = 2048
    /// Batch size of one `gridMedia(ids:)` read.
    static let detailBatchLimit = 200

    private enum Pending {
        case items(GridItemsHandover, flat: Bool, order: GridOrder)
        case timeline([TimelineRow])
        case timelinePatch(changed: [TimelineRow], removed: Set<FileID>)

        var isFlat: Bool {
            if case .items(_, let flat, _) = self { return flat }
            return false
        }
    }

    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var pending: Pending?
    @ObservationIgnored private var queuedPatches: [(changed: [TimelineRow], removed: Set<FileID>)] = []
    @ObservationIgnored private var granularity = TimelineGranularity.day
    /// Month counts that complete the timeline during the first sync (`TimelineSkeleton`); nil otherwise.
    @ObservationIgnored private var skeleton: TimelineSkeleton?
    @ObservationIgnored private var generation = 0

    // MARK: Lightweight timeline details

    @ObservationIgnored private(set) var lightweight = false
    @ObservationIgnored private var detailLibrary: LibraryStore?
    @ObservationIgnored private var stackPlan: (@Sendable () async -> TimelineStackPlan?)?
    @ObservationIgnored private var currentStackPlan: TimelineStackPlan?
    @ObservationIgnored private var timelineRowFetcher: (@Sendable (Set<FileID>) async throws -> [TimelineRow])?
    /// Observed: summary cards resolve their key photo through `detail(for:)` and update when the batch arrives.
    private var detailCache: [FileID: GridMedia] = [:]
    /// Least recently used ids first.
    @ObservationIgnored private var detailLRU: [FileID] = []
    @ObservationIgnored private var detailPending: Set<FileID> = []
    @ObservationIgnored private var detailWaiters: [@MainActor () -> Void] = []
    @ObservationIgnored private var detailTask: Task<Void, Never>?
    @ObservationIgnored private var detailGeneration = 0
    @ObservationIgnored private var detailLimit = GridFeed.detailCacheLimit
    @ObservationIgnored private var detailFetcher: (@Sendable ([FileID]) async throws -> [FileID: GridMedia])?
    @ObservationIgnored private var memoryObserver: (any NSObjectProtocol)?

    // MARK: Paged search (bounded, progressively loaded)

    @ObservationIgnored private var searchLibrary: LibraryStore?
    @ObservationIgnored private var search: LibrarySearch?
    @ObservationIgnored private var searchCursor: LibrarySearchCursor?
    @ObservationIgnored private var searchPageSize = 200
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var searchRetryAfter: ContinuousClock.Instant?
    private(set) var isLoadingMore = false
    private(set) var hasMoreSearchResults = false

    init() {
        #if canImport(UIKit)
            memoryObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleMemoryPressure() }
            }
        #endif
    }

    /// - Parameter order: how `observation` hands its items over. The default is newest first (timeline, search,
    /// archive, map, picker); albums and Similar Photos pass `.asGiven` for their own display order.
    func observe(_ observation: @escaping @Sendable () -> GridStream, flat: Bool, order: GridOrder = .newestFirst) {
        self.observation?.cancel()
        cancelSearchState()
        lightweight = false
        detailLibrary = nil
        stackPlan = nil
        currentStackPlan = nil
        timelineRowFetcher = nil
        resetDetails()
        self.observation = Task { [weak self] in
            do {
                for try await items in observation() {
                    guard let self, !Task.isCancelled else { return }
                    self.apply(items, flat: flat, order: order)
                }
            } catch {}
        }
    }

    /// Observes the Library's timeline as lightweight rows. Stacking reads a small stack plan off the main actor;
    /// details of visible tiles are loaded separately through `detail(for:)` and `requestDetails(for:completion:)`.
    func observeTimeline(
        _ library: LibraryStore, filter: MediaFilter, excludedFolders: [String], culling: CullingFilter = .all,
        stacksCopies: Bool, evidence: (any BurstEvidence)? = nil
    ) {
        observation?.cancel()
        let wasLightweight = lightweight
        let leavingSearch = searchLibrary != nil
        cancelSearchState()
        lightweight = true
        detailLibrary = library
        currentStackPlan = nil
        if stacksCopies {
            stackPlan = {
                try? await library.timelineStackPlan(filter: filter, excludedFolders: excludedFolders, culling: culling, evidence: evidence)
            }
            timelineRowFetcher = { ids in
                try await library.fetchTimelineRows(ids: ids, filter: filter, excludedFolders: excludedFolders, culling: culling)
            }
        } else {
            stackPlan = nil
            timelineRowFetcher = nil
        }
        if !wasLightweight || leavingSearch || (update.model.isEmpty && !loaded) { resetDetails() }
        let stream = library.observeTimelineUpdates(filter, excludedFolders: excludedFolders, culling: culling)
        observation = Task { [weak self] in
            do {
                for try await update in stream {
                    guard let self, !Task.isCancelled else { return }
                    switch update {
                    case .replace(let rows): self.applyTimeline(rows)
                    case .patch(let changed, let removed): self.applyTimelinePatch(changed: changed, removed: removed)
                    }
                }
            } catch {}
        }
        startDetailTaskIfNeeded()
    }

    /// Searches in pages: the first page becomes the model at once, further pages are requested with `loadMore()` as
    /// the user approaches older results. Results stay lightweight rows with bounded details (no full result array).
    func beginSearch(library: LibraryStore, search: LibrarySearch, pageSize: Int = 200) async throws {
        observation?.cancel()
        worker?.cancel()
        worker = nil
        pending = nil
        cancelSearchState()
        lightweight = true
        detailLibrary = library
        stackPlan = nil
        currentStackPlan = nil
        timelineRowFetcher = nil
        resetDetails()
        searchGeneration += 1
        let generation = searchGeneration
        searchLibrary = library
        self.search = search
        searchPageSize = max(1, pageSize)
        let page = try await library.searchPage(search, after: nil, limit: max(1, pageSize))
        guard generation == searchGeneration, !Task.isCancelled else { throw CancellationError() }
        detailFetcher = { try await library.gridMediaForSearch($0) }
        searchCursor = page.nextCursor
        hasMoreSearchResults = page.nextCursor != nil
        let sectioning = self.sectioning(flat: false)
        let base = update.model
        let built = await Task.detached(priority: .userInitiated) { GridModel(rows: page.rows, sectioning: sectioning) }.value
        guard generation == searchGeneration, !Task.isCancelled else { throw CancellationError() }
        publish(built, change: built.change(from: base))
    }

    /// Requests the next page of search results when the viewport approaches the older end of the loaded rows.
    func loadMore() {
        guard lightweight, let library = searchLibrary, let search, let cursor = searchCursor, !isLoadingMore else { return }
        if let retry = searchRetryAfter, ContinuousClock.now < retry { return }
        isLoadingMore = true
        let generation = searchGeneration
        let limit = searchPageSize
        searchTask = Task { [weak self] in
            do {
                let page = try await library.searchPage(search, after: cursor, limit: limit)
                guard let self, self.searchGeneration == generation, !Task.isCancelled else { return }
                self.searchCursor = page.nextCursor
                self.hasMoreSearchResults = page.nextCursor != nil
                self.searchRetryAfter = nil
                let arriving = page.rows
                let base = self.update.model
                let sectioning = self.sectioning(flat: false)
                // Apply the new page to the existing model instead of rebuilding every accumulated row and section.
                let built = await Task.detached(priority: .userInitiated) { () -> (GridModel, GridModel.Change) in
                    if let patched = base.applyingPatch(upserted: arriving, removed: []) {
                        return (patched.model, patched.change)
                    }
                    var byID = Dictionary(base.rows.map { ($0.fileId, $0) }, uniquingKeysWith: { first, _ in first })
                    for row in arriving { byID[row.fileId] = row }
                    let newestFirst = byID.values.sorted { a, b in
                        a.timestamp != b.timestamp ? a.timestamp > b.timestamp : a.fileId > b.fileId
                    }
                    let model = GridModel(rows: newestFirst, sectioning: sectioning, skeleton: base.skeleton, order: .newestFirst)
                    return (model, model.change(from: base))
                }.value
                guard self.searchGeneration == generation, !Task.isCancelled else { return }
                self.isLoadingMore = false
                self.publish(built.0, change: built.1)
            } catch {
                guard let self, self.searchGeneration == generation else { return }
                self.isLoadingMore = false
                // Keep the cursor; the next attempt is allowed after a short pause so a failing server does not spin.
                self.searchRetryAfter = ContinuousClock.now + .seconds(2)
            }
        }
    }

    private func cancelSearchState() {
        searchGeneration += 1
        searchTask?.cancel()
        searchTask = nil
        searchLibrary = nil
        search = nil
        searchCursor = nil
        searchRetryAfter = nil
        detailFetcher = nil
        isLoadingMore = false
        hasMoreSearchResults = false
    }

    /// The sectioning of the Library's timeline before the zoom is applied (`setZoom(step:)` changes it).
    nonisolated static let librarySectioning = GridSectioning.timeline(.day)

    /// Shows a model read before the observation started (`LibraryLaunchPrefetch`), unless the feed has items already.
    /// The observation's first result replaces it; an equal one changes nothing.
    func seed(_ model: GridModel) {
        guard !loaded, worker == nil else { return }
        if model.isLightweight { lightweight = true }
        let sectioned = model.resectioned(sectioning(flat: false), skeleton: skeleton)
        publish(sectioned, change: sectioned.change(from: update.model))
    }

    func apply(_ items: [GridMedia], flat: Bool, order: GridOrder = .newestFirst) {
        lightweight = false
        if worker == nil, items.count <= Self.inlineLimit {
            let model = GridModel(items: items, sectioning: sectioning(flat: flat), skeleton: skeleton, order: order)
            publish(model, change: model.change(from: update.model))
            return
        }
        pending = .items(GridItemsHandover(items), flat: flat, order: order)
        startWorker()
    }

    func applyTimeline(_ rows: [TimelineRow]) {
        guard lightweight else { return }
        // A full result already contains every patch queued before it.
        queuedPatches.removeAll()
        pending = .timeline(rows)
        startWorker()
    }

    /// One small change of the timeline (a favourite, metadata, an upload or a removal): applied to the existing model
    /// without rebuilding its sections and index.
    func applyTimelinePatch(changed: [TimelineRow], removed: Set<FileID>) {
        guard lightweight else { return }
        queuedPatches.append((changed: changed, removed: removed))
        startWorker()
    }

    private func startWorker() {
        guard worker == nil else { return }
        generation += 1
        let generation = generation
        worker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let next: Pending
                if let full = self.pending {
                    next = full
                    self.pending = nil
                } else if !self.queuedPatches.isEmpty {
                    let patch = self.queuedPatches.removeFirst()
                    next = .timelinePatch(changed: patch.changed, removed: patch.removed)
                } else {
                    break
                }
                let base = self.update
                let built = await self.build(next, base: base)
                guard !Task.isCancelled else { break }
                if let built {
                    if let stack = built.stack { self.currentStackPlan = stack }
                    if self.update.revision == base.revision {
                        self.publish(built.model, change: built.change)
                    } else {
                        // The granularity or the skeleton changed while the model was built.
                        self.publish(
                            built.model.resectioned(self.sectioningFor(flat: next.isFlat), skeleton: self.skeleton), change: .structure)
                    }
                }
                if case .timelinePatch = next {
                    // Patches are already coalesced by the store; apply the next one at once.
                    continue
                }
                if self.pending != nil || !self.queuedPatches.isEmpty { continue }
                try? await Task.sleep(for: Self.coalesceInterval)
            }
            // A cancelled worker must not clear its successor.
            if let self, self.generation == generation { self.worker = nil }
        }
    }

    private func build(
        _ next: Pending, base: GridFeed.Update
    ) async -> (model: GridModel, change: GridModel.Change, stack: TimelineStackPlan?)? {
        switch next {
        case .items(let handover, let flat, let order):
            let sectioning = self.sectioningFor(flat: flat)
            let skeleton = self.skeleton
            let built = await Task.detached(priority: .userInitiated) {
                let model = GridModel(items: handover.take(), sectioning: sectioning, skeleton: skeleton, order: order)
                return (model, model.change(from: base.model))
            }.value
            return (built.0, built.1, nil)
        case .timeline(let rows):
            let sectioning = self.sectioningFor(flat: false)
            let skeleton = self.skeleton
            let stackPlan = self.stackPlan
            let built = await Task.detached(priority: .userInitiated) { () -> (GridModel, GridModel.Change, TimelineStackPlan?) in
                var tiles = rows
                var plan: TimelineStackPlan?
                if let stackPlan {
                    let fetched = await stackPlan()
                    plan = fetched ?? TimelineStackPlan()
                    if let fetched { tiles = fetched.apply(to: rows) }
                }
                let model = GridModel(rows: tiles, sectioning: sectioning, skeleton: skeleton)
                return (model, model.change(from: base.model), plan)
            }.value
            return built
        case .timelinePatch(let changed, let removed):
            let baseModel = base.model
            // Stack membership depends on files, times and removals, not on a favourite change. Only refresh the stack
            // plan for new/moved/removed rows; plain content changes stay on the fast incremental path.
            let stackRelevant: Bool = {
                guard stackPlan != nil else { return false }
                if !removed.isEmpty { return true }
                return changed.contains { row in
                    guard let old = baseModel.row(id: row.fileId) else { return true }
                    return old.timestamp != row.timestamp
                }
            }()
            let freshPlan: TimelineStackPlan? = stackRelevant ? await stackPlan?() ?? TimelineStackPlan() : nil
            let currentPlan = self.currentStackPlan
            let rowFetcher = self.timelineRowFetcher
            return await Task.detached(priority: .userInitiated) { () -> (GridModel, GridModel.Change, TimelineStackPlan?) in
                if let plan = freshPlan {
                    // Re-apply the fresh plan to the existing lightweight rows plus the changed/new rows and any old
                    // hidden member that becomes visible (for example when a stack's leader was removed). Hidden members
                    // stay out of the model, and leaders get their current member list without stale ids.
                    let newlyVisible = (currentPlan?.hidden ?? []).subtracting(plan.hidden).subtracting(removed)
                    var extraRows: [TimelineRow] = []
                    if !newlyVisible.isEmpty, let rowFetcher { extraRows = (try? await rowFetcher(newlyVisible)) ?? [] }
                    var byID: [FileID: TimelineRow] = [:]
                    byID.reserveCapacity(baseModel.count + changed.count + extraRows.count)
                    func strip(_ row: TimelineRow) -> TimelineRow {
                        var row = row
                        row.stack = []
                        row.stackIsBurst = false
                        return row
                    }
                    for row in baseModel.rows { byID[row.fileId] = strip(row) }
                    for row in changed { byID[row.fileId] = strip(row) }
                    for row in extraRows { byID[row.fileId] = strip(row) }
                    for id in removed { byID[id] = nil }
                    let newestFirst = byID.values.sorted { a, b in
                        a.timestamp != b.timestamp ? a.timestamp > b.timestamp : a.fileId > b.fileId
                    }
                    let model = GridModel(
                        rows: plan.apply(to: newestFirst), sectioning: baseModel.sectioning, skeleton: baseModel.skeleton,
                        order: .newestFirst)
                    return (model, model.change(from: baseModel), plan)
                }
                // The store's rows carry no stack metadata; keep the stack of the tile the change belongs to.
                let adjusted = changed.map { row -> TimelineRow in
                    var row = row
                    if let old = baseModel.row(id: row.fileId) {
                        row.stack = old.stack
                        row.stackIsBurst = old.stackIsBurst
                    }
                    return row
                }
                if let patched = baseModel.applyingPatch(upserted: adjusted, removed: removed) {
                    return (patched.model, patched.change, nil)
                }
                // Skeleton or a non-standard model: rebuild, still without the store round trip.
                var byID = Dictionary(uniqueKeysWithValues: baseModel.rows.map { ($0.fileId, $0) })
                for row in adjusted { byID[row.fileId] = row }
                for id in removed { byID[id] = nil }
                let display = byID.values.sorted { a, b in a.timestamp != b.timestamp ? a.timestamp < b.timestamp : a.fileId < b.fileId }
                let model = GridModel(
                    rows: display, sectioning: baseModel.sectioning, skeleton: baseModel.skeleton, order: .asGiven)
                return (model, model.change(from: baseModel), nil)
            }.value
        }
    }

    /// The zoom step the grid shows. It lives here, next to the model, so that a zoom change and the sections that go
    /// with it (days, months, years) reach the grid in one update.
    private(set) var zoomStep = GridColumns.default

    func setZoom(step: Int) {
        guard step != zoomStep || GridColumns.granularity(step: step) != granularity else { return }
        zoomStep = step
        setGranularity(GridColumns.granularity(step: step))
    }

    /// Days, months or years (follows the zoom). Cheap: the items stay, only the section ranges are rebuilt.
    func setGranularity(_ granularity: TimelineGranularity) {
        guard granularity != self.granularity else { return }
        self.granularity = granularity
        guard case .timeline = update.model.sectioning else { return }
        let model = update.model.resectioned(.timeline(granularity))
        // Zoom changes layout, not photo metadata; keep the viewport's warm detail cache.
        publish(model, change: .structure, preserveDetails: true)
    }

    /// Completes the timeline with placeholder tiles from the server's month counts while the first sync runs; nil when
    /// it is over or the server has no counts (stock servers). Cheap: only the sections are rebuilt.
    func setSkeleton(_ skeleton: TimelineSkeleton?) {
        guard skeleton != self.skeleton else { return }
        self.skeleton = skeleton
        guard case .timeline = update.model.sectioning else { return }
        let model = update.model.resectioned(update.model.sectioning, skeleton: skeleton)
        publish(model, change: model.change(from: update.model), preserveDetails: true)
    }

    private func sectioning(flat: Bool) -> GridSectioning {
        flat ? .flat : .timeline(granularity)
    }

    private func sectioningFor(flat: Bool) -> GridSectioning {
        flat ? .flat : .timeline(granularity)
    }

    private func publish(_ model: GridModel, change: GridModel.Change, preserveDetails: Bool = false) {
        if !preserveDetails {
            invalidateDetails(for: change, in: model)
        }
        if !model.isEmpty { LaunchMetrics.shared.reached(.libraryData) }
        if change != .none || !loaded {
            update = Update(model: model, revision: update.revision + 1, change: change)
        }
        loaded = true
    }

    private func invalidateDetails(for change: GridModel.Change, in model: GridModel) {
        switch change {
        case .content(let ids):
            invalidateDetails(ids)
        case .sections(let changes):
            if !changes.content.isEmpty { invalidateDetails(changes.content) }
            for index in changes.reloaded {
                if let section = model.sections[safe: index] {
                    // In a dense month only cached tiles have detail metadata to invalidate. Avoid walking
                    // thousands of uncached rows for one section reload, but retain the cheap small-section path.
                    let ids: Set<FileID>
                    if section.range.count <= detailCache.count {
                        ids = Set(section.range.compactMap { model.fileId(at: $0) })
                    } else {
                        ids = Set(
                            detailCache.keys.filter { id in
                                model.index(of: id).map(section.range.contains) ?? false
                            })
                    }
                    invalidateDetails(ids)
                }
            }
        case .structure:
            // A full reload can include rows whose details changed without a named content change: drop stale details.
            if lightweight {
                detailCache.removeAll()
                detailLRU.removeAll()
            }
        case .none:
            break
        }
    }

    // MARK: Details (lightweight timeline)

    /// The detailed item of a tile, from the bounded cache (or the model for detailed feeds).
    func detail(for id: FileID) -> GridMedia? {
        if !lightweight { return update.model[id] }
        guard let item = detailCache[id] else { return nil }
        touchDetail(id)
        return item
    }

    /// Reads details for these ids when they are not cached yet, in one batched query (coalescing requests made in the
    /// same turn, e.g. all visible cells and prefetching) and calls `completion` on the main actor when a batch arrived.
    func requestDetails(for ids: [FileID], completion: @escaping @MainActor () -> Void = {}) {
        guard lightweight else { return }
        var missing: [FileID] = []
        var seen = Set<FileID>()
        for id in ids where detailCache[id] == nil && !detailPending.contains(id) && seen.insert(id).inserted {
            missing.append(id)
        }
        if !missing.isEmpty { detailPending.formUnion(missing) }
        if !missing.isEmpty || !detailPending.isEmpty {
            detailWaiters.append(completion)
        }
        guard !detailPending.isEmpty else {
            if missing.isEmpty { completion() }
            return
        }
        // Before `observeTimeline` has set the library (a seeded launch model): the pending ids wait for it.
        guard detailLibrary != nil else { return }
        startDetailTaskIfNeeded()
    }

    private func startDetailTaskIfNeeded() {
        guard detailLibrary != nil, detailTask == nil, !detailPending.isEmpty else { return }
        let generation = detailGeneration
        detailTask = Task { [weak self] in
            // One turn for the viewport and prefetch windows to add their ids to the same batch.
            try? await Task.sleep(for: .milliseconds(12))
            var failures = 0
            while !Task.isCancelled {
                guard let self, self.detailGeneration == generation, !self.detailPending.isEmpty else { break }
                let batch = Array(self.detailPending.prefix(Self.detailBatchLimit))
                self.detailPending.subtract(batch)
                guard let library = self.detailLibrary else { break }
                let loaded: [FileID: GridMedia]?
                if let fetcher = self.detailFetcher {
                    loaded = try? await fetcher(batch)
                } else {
                    loaded = try? await library.gridMedia(batch)
                }
                guard !Task.isCancelled, self.detailGeneration == generation else { return }
                guard let loaded else {
                    // Keep the batch for a short retry instead of asking the cells in a loop.
                    failures += 1
                    self.detailPending.formUnion(batch)
                    if failures >= 3 {
                        self.detailPending.subtract(batch)
                        self.detailWaiters.removeAll()
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                    continue
                }
                failures = 0
                self.storeDetails(loaded.values)
                self.detailsRevision += 1
                let waiters = self.detailWaiters
                self.detailWaiters.removeAll()
                for waiter in waiters { waiter() }
            }
            if let self, self.detailGeneration == generation { self.detailTask = nil }
        }
    }

    private func storeDetails(_ items: some Sequence<GridMedia>) {
        for item in items {
            if detailCache.updateValue(item, forKey: item.fileId) != nil {
                touchDetail(item.fileId)
            } else {
                // A new id cannot already be in the LRU.
                detailLRU.append(item.fileId)
            }
        }
        evictDetails(to: detailLimit)
    }

    private func evictDetails(to limit: Int) {
        let excess = detailLRU.count - max(0, limit)
        guard excess > 0 else { return }
        for id in detailLRU.prefix(excess) { detailCache.removeValue(forKey: id) }
        detailLRU.removeFirst(excess)
    }

    private func touchDetail(_ id: FileID) {
        if let index = detailLRU.firstIndex(of: id) {
            detailLRU.remove(at: index)
        }
        detailLRU.append(id)
    }

    private func invalidateDetails(_ ids: Set<FileID>) {
        guard lightweight, !ids.isEmpty else { return }
        for id in ids { detailCache.removeValue(forKey: id) }
        detailLRU.removeAll(where: ids.contains)
    }

    /// Reduces the detail cache to `limit` entries (memory pressure, tests).
    func trimDetailCache(to limit: Int = GridFeed.detailCacheLimit / 2) {
        evictDetails(to: limit)
        detailsRevision += 1
    }

    /// The system's memory warning: keep only what is needed at once.
    func handleMemoryPressure() {
        trimDetailCache(to: min(256, detailLimit))
    }

    private func resetDetails() {
        detailGeneration += 1
        detailTask?.cancel()
        detailTask = nil
        detailPending.removeAll()
        detailWaiters.removeAll()
        detailCache.removeAll()
        detailLRU.removeAll()
    }

    func cancel() {
        observation?.cancel()
        worker?.cancel()
        worker = nil
        pending = nil
        queuedPatches.removeAll()
        cancelSearchState()
        currentStackPlan = nil
        timelineRowFetcher = nil
        resetDetails()
    }
}

/// Items on their way to the model builder, given out once and not kept: a large library is then turned round in place
/// instead of being copied while both copies are alive (`GridModel.init`).
final class GridItemsHandover: Sendable {
    private let items: Mutex<[GridMedia]>

    init(_ items: [GridMedia]) { self.items = Mutex(items) }

    func take() -> [GridMedia] {
        items.withLock { items in
            let taken = items
            items = []
            return taken
        }
    }
}

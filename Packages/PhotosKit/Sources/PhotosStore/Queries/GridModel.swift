// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import PhotosDomain
import PhotosModel

/// A section of the grid: a range of the flat item list. Titles are formatted by the UI, and only for visible headers.
public struct GridSection: Hashable, Sendable, Identifiable {
    public enum Kind: Sendable, Hashable {
        /// One section without a header (albums, places, search results).
        case flat
        case day, month, year
    }

    /// `YYYYMMDD`, `YYYYMM` or `YYYY` in the local calendar; 0 for the flat section.
    public var id: Int
    public var kind: Kind
    public var date: Date
    /// Day sections: the first (oldest) day of its month in display order, whose header also carries the month title.
    public var startsMonth: Bool
    public var year: Int?
    /// Range into the grid's flat items.
    public var range: Range<Int>
    /// Tiles before the items that stand for older photos not loaded yet (`TimelineSkeleton`, during the first sync).
    /// They have no item: the grid draws an empty tile.
    public var placeholders: Int

    public init(id: Int, kind: Kind, date: Date, startsMonth: Bool, year: Int?, range: Range<Int>, placeholders: Int = 0) {
        self.id = id
        self.kind = kind
        self.date = date
        self.startsMonth = startsMonth
        self.year = year
        self.range = range
        self.placeholders = placeholders
    }

    /// Tiles of the section: its items and its placeholders.
    public var tileCount: Int { range.count + placeholders }
}

/// How a grid cuts its items into sections.
public enum GridSectioning: Sendable, Hashable {
    case flat
    case timeline(TimelineGranularity)
}

/// How the items handed to a grid are ordered.
public enum GridOrder: Sendable, Hashable {
    /// The producer hands the items over newest first (timeline, search, archive, map, picker). The grid shows them
    /// oldest first, newest at the bottom, as in Apple Photos: the model reverses them once.
    case newestFirst
    /// The items are already in the order the grid shows them: oldest first (albums by their sort order) or by
    /// relevance (Similar Photos). The model keeps them as they are.
    case asGiven
}

/// What the platform grids show: the items of a query in display order, their sections and an index by file id.
/// Queries hand their items over newest first (default) or in display order (`GridOrder.asGiven`); the model reverses
/// newest-first lists once.
///
/// The Library's timeline stores only lightweight `TimelineRow` values (`GridModel(rows:)`), without strings and
/// preview metadata. Other grids keep detailed `GridMedia` values (`GridModel(items:)`). Both share sectioning,
/// lookup, ordering and change tracking, so the platform grids work on either without multiplying the library in memory.
///
/// A value type that is built off the main actor (`GridModel.init` is the expensive part) and handed to the
/// collection view as a whole; the collection view data sources only read ranges from it.
public struct GridModel: Sendable {
    enum Storage: Sendable {
        case detailed([GridMedia])
        case lightweight([TimelineRow])
    }

    private var storage: Storage
    public private(set) var sections: [GridSection]
    public private(set) var sectioning: GridSectioning
    /// The month counts the timeline is completed with while the first sync runs; nil otherwise.
    public private(set) var skeleton: TimelineSkeleton?
    /// How the items were handed over: `.newestFirst` puts the newest photos at the bottom, where the grid opens.
    public let order: GridOrder
    private var indexById: [FileID: Int]

    /// Detailed items. Empty for a lightweight timeline model: use `row(section:item:)` and load `GridMedia` details on demand.
    public var items: [GridMedia] {
        switch storage {
        case .detailed(let items): items
        case .lightweight: []
        }
    }

    /// True for the Library's lightweight timeline model.
    public var isLightweight: Bool {
        if case .lightweight = storage { true } else { false }
    }

    /// The lightweight rows in display order (oldest first). For a detailed model they are derived from its items.
    public var rows: [TimelineRow] {
        switch storage {
        case .lightweight(let rows): rows
        case .detailed(let items): items.map(TimelineRow.init)
        }
    }

    public static let empty = GridModel(items: [], sectioning: .flat)

    /// - Parameters:
    ///   - items: the query's items, newest first unless `order` says they are already in display order.
    ///   - sectioning: flat (albums, search) or the timeline at a granularity.
    ///   - skeleton: the server's month counts while the first sync loads the older months (`TimelineSkeleton`).
    ///   - order: whether `items` arrive newest first (reversed for display) or in display order (kept).
    public init(
        items: consuming [GridMedia], sectioning: GridSectioning, skeleton: TimelineSkeleton? = nil,
        order: GridOrder = .newestFirst, calendar: Calendar = .current
    ) {
        // In place: a caller that hands its list over (`consume`) needs no second copy of a large library.
        var display = items
        if order == .newestFirst { display.reverse() }
        self.storage = .detailed(display)
        self.order = order
        self.sectioning = sectioning
        self.skeleton = skeleton
        sections = Self.makeSections(display, timestamp: \.timestamp, sectioning: sectioning, skeleton: skeleton, calendar: calendar)
        indexById = Self.makeIndex(display.map(\.fileId))
    }

    /// The Library's timeline: lightweight rows without strings or preview metadata.
    public init(
        rows: consuming [TimelineRow], sectioning: GridSectioning, skeleton: TimelineSkeleton? = nil,
        order: GridOrder = .newestFirst, calendar: Calendar = .current
    ) {
        var display = rows
        if order == .newestFirst { display.reverse() }
        self.storage = .lightweight(display)
        self.order = order
        self.sectioning = sectioning
        self.skeleton = skeleton
        sections = Self.makeSections(display, timestamp: \.timestamp, sectioning: sectioning, skeleton: skeleton, calendar: calendar)
        indexById = Self.makeIndex(display.map(\.fileId))
    }

    static func makeIndex(_ ids: [FileID]) -> [FileID: Int] {
        var index: [FileID: Int] = [:]
        index.reserveCapacity(ids.count)
        for (position, id) in ids.enumerated() where index[id] == nil { index[id] = position }
        return index
    }

    /// The same items cut differently (zoom changed the granularity, the skeleton came or went): only the sections are
    /// rebuilt.
    public func resectioned(_ sectioning: GridSectioning, skeleton: TimelineSkeleton?, calendar: Calendar = .current) -> GridModel {
        guard sectioning != self.sectioning || skeleton != self.skeleton else { return self }
        var copy = self
        copy.sectioning = sectioning
        copy.skeleton = skeleton
        switch storage {
        case .detailed(let items):
            copy.sections = Self.makeSections(items, timestamp: \.timestamp, sectioning: sectioning, skeleton: skeleton, calendar: calendar)
        case .lightweight(let rows):
            copy.sections = Self.makeSections(rows, timestamp: \.timestamp, sectioning: sectioning, skeleton: skeleton, calendar: calendar)
        }
        return copy
    }

    /// The same items cut differently, with the same skeleton.
    public func resectioned(_ sectioning: GridSectioning, calendar: Calendar = .current) -> GridModel {
        resectioned(sectioning, skeleton: skeleton, calendar: calendar)
    }

    static func makeSections<C: RandomAccessCollection>(
        _ elements: C, timestamp: (C.Element) -> Date, sectioning: GridSectioning, skeleton: TimelineSkeleton?, calendar: Calendar
    ) -> [GridSection] {
        switch sectioning {
        case .flat:
            guard !elements.isEmpty, let first = elements.first else { return [] }
            return [GridSection(id: 0, kind: .flat, date: timestamp(first), startsMonth: false, year: nil, range: 0..<elements.count)]
        case .timeline(let granularity):
            let months = TimelineSections.group(elements, calendar: calendar, timestamp: timestamp)
            let sections = TimelineSections.sections(of: months, granularity: granularity).map { section in
                let kind: GridSection.Kind =
                    switch section.granularity {
                    case .day: .day
                    case .month: .month
                    case .year: .year
                    }
                return GridSection(
                    id: section.id, kind: kind, date: section.date, startsMonth: section.startsMonth, year: section.year,
                    range: section.range)
            }
            guard let skeleton, !skeleton.isEmpty else { return sections }
            return completed(sections, itemCount: elements.count, skeleton: skeleton, granularity: granularity, calendar: calendar)
        }
    }

    /// The loaded sections with the skeleton's placeholders before them (display order is oldest first): the rest of
    /// the oldest loaded month as leading placeholder tiles of the first loaded section, and a section of placeholder
    /// tiles for every older month (or year), oldest first. Months at day granularity get a month section, with the id
    /// `YYYYMM00`, so that ids still ascend.
    static func completed(
        _ loaded: [GridSection], itemCount: Int, skeleton: TimelineSkeleton, granularity: TimelineGranularity, calendar: Calendar
    ) -> [GridSection] {
        var sections = loaded
        let oldestBucket = loaded.first.map { TimelineSkeleton.bucket(ofSectionId: $0.id, granularity: granularity) }
        var loadedInOldest = 0
        if let oldestBucket {
            for section in loaded {
                guard TimelineSkeleton.bucket(ofSectionId: section.id, granularity: granularity) == oldestBucket else { break }
                loadedInOldest += section.range.count
            }
        }
        let missing = skeleton.placeholders(granularity: granularity, oldestBucket: oldestBucket, loadedInOldestBucket: loadedInOldest)
        if missing.leading > 0, !sections.isEmpty { sections[0].placeholders = missing.leading }
        var older: [GridSection] = []
        older.reserveCapacity(missing.older.count)
        for bucket in missing.older {
            let year = granularity == .year ? bucket.key : bucket.key / 100
            let month = granularity == .year ? 1 : bucket.key % 100
            let date = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? Date(timeIntervalSince1970: 0)
            older.append(
                GridSection(
                    id: granularity == .day ? bucket.key * 100 : bucket.key, kind: granularity == .year ? .year : .month, date: date,
                    startsMonth: true, year: year, range: itemCount..<itemCount, placeholders: bucket.count))
        }
        return older + sections
    }

    // MARK: Lookup

    public var isEmpty: Bool {
        switch storage {
        case .detailed(let items): items.isEmpty
        case .lightweight(let rows): rows.isEmpty
        }
    }
    /// The grid has something to show: items, or the skeleton's placeholder tiles.
    public var hasTiles: Bool { !sections.isEmpty }
    public var count: Int {
        switch storage {
        case .detailed(let items): items.count
        case .lightweight(let rows): rows.count
        }
    }
    public var hasHeaders: Bool { sectioning != .flat }

    /// File ids in display order (viewer context).
    public var ids: [FileID] {
        switch storage {
        case .detailed(let items): items.map(\.fileId)
        case .lightweight(let rows): rows.map(\.fileId)
        }
    }

    /// Detailed item by id; nil for a lightweight timeline (load details with `LibraryStore.gridMedia(_:)`).
    public subscript(id: FileID) -> GridMedia? {
        guard case .detailed(let items) = storage else { return nil }
        return indexById[id].map { items[$0] }
    }

    /// The detailed item at a tile of a section; nil for a lightweight timeline or a placeholder tile.
    public func item(section: Int, item: Int) -> GridMedia? {
        guard case .detailed(let items) = storage, let index = flatIndex(section: section, item: item) else { return nil }
        return items[index]
    }

    /// The lightweight row at a tile of a section; nil for a leading placeholder tile.
    public func row(section: Int, item: Int) -> TimelineRow? {
        guard let index = flatIndex(section: section, item: item) else { return nil }
        return row(at: index)
    }

    /// The lightweight row at a flat index in display order.
    public func row(at index: Int) -> TimelineRow? {
        switch storage {
        case .lightweight(let rows):
            rows.indices.contains(index) ? rows[index] : nil
        case .detailed(let items):
            items.indices.contains(index) ? TimelineRow(items[index]) : nil
        }
    }

    /// The lightweight row of an item id; nil when it is not in the grid.
    public func row(id: FileID) -> TimelineRow? {
        indexById[id].flatMap(row(at:))
    }

    /// File id at a flat index in display order.
    public func fileId(at index: Int) -> FileID? {
        switch storage {
        case .lightweight(let rows):
            rows.indices.contains(index) ? rows[index].fileId : nil
        case .detailed(let items):
            items.indices.contains(index) ? items[index].fileId : nil
        }
    }

    /// File id at a tile of a section; nil for leading placeholder tiles.
    public func fileId(section: Int, item: Int) -> FileID? {
        flatIndex(section: section, item: item).flatMap(fileId(at:))
    }

    /// Tiles of a section, placeholders included.
    public func numberOfItems(inSection section: Int) -> Int {
        sections.indices.contains(section) ? sections[section].tileCount : 0
    }

    /// Position of a flat index as (section, item), the item counting the section's leading placeholder tiles.
    public func position(ofIndex index: Int) -> (section: Int, item: Int)? {
        guard index >= 0, index < count, !sections.isEmpty else { return nil }
        // Placeholder-only sections (older months still loading) sit at the front with an empty range.
        var low = 0
        while low < sections.count, sections[low].range.isEmpty { low += 1 }
        var high = sections.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = sections[mid].range
            if range.lowerBound > index {
                high = mid - 1
            } else if range.upperBound <= index {
                low = mid + 1
            } else {
                return (mid, index - range.lowerBound + sections[mid].placeholders)
            }
        }
        return nil
    }

    public func position(of id: FileID) -> (section: Int, item: Int)? {
        indexById[id].flatMap(position(ofIndex:))
    }

    /// The item's flat index in display order, nil when it is not in the grid.
    public func index(of id: FileID) -> Int? {
        indexById[id]
    }

    public func flatIndex(section: Int, item: Int) -> Int? {
        guard sections.indices.contains(section) else { return nil }
        let section = sections[section]
        let offset = item - section.placeholders
        guard offset >= 0 else { return nil }
        let index = section.range.lowerBound + offset
        return section.range.contains(index) ? index : nil
    }

    /// Sections that start a year, oldest first (year index, scrubber ticks from the top down).
    public var yearStarts: [(year: Int, section: Int)] {
        var result: [(Int, Int)] = []
        for (index, section) in sections.enumerated() {
            guard let year = section.year, result.last?.0 != year else { continue }
            result.append((year, index))
        }
        return result
    }

    // MARK: Changes

    /// What a collection view has to do to get from one model to the next.
    public enum Change: Sendable, Equatable {
        case none
        /// Same items in the same sections; these changed their content (favourite, etag…): reconfigure them.
        case content(Set<FileID>)
        /// Some sections came, went or hold other items; all others are as before. A collection view applies this as a
        /// batch update of those sections instead of reloading everything (an upload adds a photo to today's section).
        case sections(SectionChanges)
        /// Too much changed, or the sectioning did: reload.
        case structure
    }

    /// The sections that differ between two models with the same sectioning.
    public struct SectionChanges: Sendable, Equatable {
        /// Sections of the old model that are gone (old indexes).
        public var deleted: IndexSet
        /// Sections of the new model that are new (new indexes).
        public var inserted: IndexSet
        /// Sections of both whose items or header changed (old indexes, as a batch update wants them).
        public var reloaded: IndexSet
        /// Items whose content changed in sections that are otherwise the same.
        public var content: Set<FileID>

        public init(deleted: IndexSet = [], inserted: IndexSet = [], reloaded: IndexSet = [], content: Set<FileID> = []) {
            self.deleted = deleted
            self.inserted = inserted
            self.reloaded = reloaded
            self.content = content
        }

        public var sectionCount: Int { deleted.count + inserted.count + reloaded.count }
    }

    /// Above this many changed sections a reload is not slower than the batch update and easier on the view.
    static func maxSectionChanges(sections: Int) -> Int { max(64, sections / 8) }

    public func change(from old: GridModel) -> Change {
        switch (old.storage, storage) {
        case (.detailed(let before), .detailed(let after)):
            return detailedChange(from: old, before: before, after: after)
        case (.lightweight(let before), .lightweight(let after)):
            if before.count == after.count, old.sections == sections {
                var changed: Set<FileID> = []
                var same = true
                for index in before.indices {
                    let oldRow = before[index]
                    let newRow = after[index]
                    if oldRow.fileId != newRow.fileId {
                        same = false
                        break
                    }
                    if oldRow != newRow { changed.insert(newRow.fileId) }
                }
                if same { return changed.isEmpty ? .none : .content(changed) }
            }
            return sectionChange(from: old)
        default:
            return .structure
        }
    }

    private func detailedChange(from old: GridModel, before: [GridMedia], after: [GridMedia]) -> Change {
        if before.count == after.count, old.sections == sections {
            var changed: Set<FileID> = []
            var same = true
            for index in before.indices {
                let previous = before[index]
                let next = after[index]
                if previous.fileId != next.fileId {
                    same = false
                    break
                }
                if previous != next { changed.insert(next.fileId) }
            }
            if same { return changed.isEmpty ? .none : .content(changed) }
        }
        return sectionChange(from: old)
    }

    /// Applies an incremental update to a lightweight timeline without rebuilding the whole model: content changes
    /// (favourite, metadata, stack) keep rows, sections and the index in place and only touch the changed rows; insertions,
    /// deletions and date changes rebuild only the rows and sections while unrelated tiles keep their identity. Returns
    /// nil for detailed models, skeletons or a non-display order (the caller then builds a full model).
    public func applyingPatch(upserted: [TimelineRow], removed: Set<FileID>) -> (model: GridModel, change: Change)? {
        guard case .lightweight(let before) = storage, order == .newestFirst, skeleton == nil else { return nil }
        var upsertByID: [FileID: TimelineRow] = [:]
        upsertByID.reserveCapacity(upserted.count)
        for row in upserted { upsertByID[row.fileId] = row }
        var removedExisting = Set<FileID>()
        for id in removed where indexById[id] != nil { removedExisting.insert(id) }
        var changedIDs = Set<FileID>()
        var inPlace = Set<FileID>()
        var structural = !removedExisting.isEmpty
        for (id, row) in upsertByID {
            if let index = indexById[id] {
                let old = before[index]
                if old == row { continue }
                changedIDs.insert(id)
                if old.timestamp != row.timestamp {
                    structural = true
                } else {
                    inPlace.insert(id)
                }
            } else {
                changedIDs.insert(id)
                structural = true
            }
        }
        if !structural {
            guard !inPlace.isEmpty else { return (self, .none) }
            var rows = before
            for id in inPlace {
                if let index = indexById[id], let row = upsertByID[id] { rows[index] = row }
            }
            var copy = self
            copy.storage = .lightweight(rows)
            return (copy, .content(changedIDs))
        }
        // Rows are in display order (oldest first, then file id); keep them in that order when inserting.
        let moved = Set(
            upsertByID.keys.filter { id in
                guard let index = indexById[id] else { return false }
                return before[index].timestamp != upsertByID[id]!.timestamp
            })
        let replacing = removedExisting.union(moved)
        var kept: [TimelineRow] = []
        kept.reserveCapacity(before.count - replacing.count + upsertByID.count)
        for row in before where !replacing.contains(row.fileId) {
            kept.append(upsertByID[row.fileId] ?? row)
        }
        let arriving = upsertByID.values
            .filter { row in
                guard let index = indexById[row.fileId] else { return true }
                return before[index].timestamp != row.timestamp
            }
            .sorted { a, b in a.timestamp != b.timestamp ? a.timestamp < b.timestamp : a.fileId < b.fileId }
        var merged: [TimelineRow] = []
        merged.reserveCapacity(kept.count + arriving.count)
        var left = 0
        var right = 0
        while left < kept.count, right < arriving.count {
            let a = kept[left]
            let b = arriving[right]
            if a.timestamp != b.timestamp ? a.timestamp < b.timestamp : a.fileId < b.fileId {
                merged.append(a)
                left += 1
            } else {
                merged.append(b)
                right += 1
            }
        }
        if left < kept.count { merged.append(contentsOf: kept[left...]) }
        if right < arriving.count { merged.append(contentsOf: arriving[right...]) }
        let newSections: [GridSection]
        switch sectioning {
        case .flat:
            if let first = merged.first {
                newSections = [
                    GridSection(id: 0, kind: .flat, date: first.timestamp, startsMonth: false, year: nil, range: 0..<merged.count)
                ]
            } else {
                newSections = []
            }
        case .timeline:
            newSections = Self.makeSections(merged, timestamp: \.timestamp, sectioning: sectioning, skeleton: nil, calendar: .current)
        }
        let newIndex = Self.makeIndex(merged.map(\.fileId))
        var copy = self
        copy.storage = .lightweight(merged)
        copy.sections = newSections
        copy.indexById = newIndex
        guard !before.isEmpty, !merged.isEmpty else { return (copy, .structure) }
        var oldAffected = Set<Int>()
        var newAffected = Set<Int>()
        for id in changedIDs {
            if let oldIndex = indexById[id], let section = Self.sectionIndex(containing: oldIndex, in: sections) {
                oldAffected.insert(section)
            }
            if let newIndex = newIndex[id], let section = Self.sectionIndex(containing: newIndex, in: newSections) {
                newAffected.insert(section)
            }
        }
        let oldIDs = sections.map(\.id)
        let newIDs = newSections.map(\.id)
        var oldPosition = 0
        var newPosition = 0
        var changes = SectionChanges()
        while oldPosition < sections.count || newPosition < newSections.count {
            if oldPosition < sections.count, newPosition < newSections.count, oldIDs[oldPosition] == newIDs[newPosition] {
                let a = sections[oldPosition]
                let b = newSections[newPosition]
                if a.kind != b.kind || a.date != b.date || a.startsMonth != b.startsMonth || a.year != b.year
                    || a.range.count != b.range.count || a.placeholders != b.placeholders || oldAffected.contains(oldPosition)
                    || newAffected.contains(newPosition)
                {
                    changes.reloaded.insert(oldPosition)
                }
                oldPosition += 1
                newPosition += 1
            } else if newPosition >= newSections.count
                || (oldPosition < sections.count && oldIDs[oldPosition] < newIDs[newPosition])
            {
                changes.deleted.insert(oldPosition)
                oldPosition += 1
            } else {
                changes.inserted.insert(newPosition)
                newPosition += 1
            }
        }
        if changes.sectionCount == 0 || changes.sectionCount > Self.maxSectionChanges(sections: newSections.count) {
            return (copy, .structure)
        }
        return (copy, .sections(changes))
    }

    static func sectionIndex(containing flatIndex: Int, in sections: [GridSection]) -> Int? {
        var low = 0
        var high = sections.count - 1
        while low <= high {
            let middle = (low + high) / 2
            let section = sections[middle]
            if flatIndex < section.range.lowerBound {
                high = middle - 1
            } else if flatIndex >= section.range.upperBound {
                low = middle + 1
            } else {
                return middle
            }
        }
        return nil
    }

    /// Compares the sections by id. Both lists are in display order, so their ids go strictly up (dates, oldest first)
    /// and one merge pass finds what came, went or changed.
    func sectionChange(from old: GridModel) -> Change {
        guard old.sectioning == sectioning, !old.sections.isEmpty, !sections.isEmpty, Self.idsAscend(old.sections),
            Self.idsAscend(sections)
        else { return .structure }
        var changes = SectionChanges()
        let limit = Self.maxSectionChanges(sections: sections.count)
        var oldIndex = 0
        var newIndex = 0
        while oldIndex < old.sections.count || newIndex < sections.count {
            if oldIndex < old.sections.count, newIndex < sections.count, old.sections[oldIndex].id == sections[newIndex].id {
                let before = old.sections[oldIndex]
                let after = sections[newIndex]
                if before.kind != after.kind || before.date != after.date || before.startsMonth != after.startsMonth
                    || before.year != after.year || before.range.count != after.range.count
                    || before.placeholders != after.placeholders
                {
                    changes.reloaded.insert(oldIndex)
                } else {
                    var reload = false
                    var content: [FileID] = []
                    for offset in 0..<after.range.count {
                        let oldFlat = before.range.lowerBound + offset
                        let newFlat = after.range.lowerBound + offset
                        guard let oldId = old.fileId(at: oldFlat), let newId = fileId(at: newFlat) else {
                            reload = true
                            break
                        }
                        if oldId != newId {
                            reload = true
                            break
                        }
                        if !Self.sameContent(old: old, oldFlat: oldFlat, new: self, newFlat: newFlat) {
                            content.append(newId)
                        }
                    }
                    if reload { changes.reloaded.insert(oldIndex) } else { changes.content.formUnion(content) }
                }
                oldIndex += 1
                newIndex += 1
            } else if newIndex >= sections.count || (oldIndex < old.sections.count && old.sections[oldIndex].id < sections[newIndex].id) {
                changes.deleted.insert(oldIndex)
                oldIndex += 1
            } else {
                changes.inserted.insert(newIndex)
                newIndex += 1
            }
            if changes.sectionCount > limit { return .structure }
        }
        if changes.sectionCount == 0 { return changes.content.isEmpty ? .none : .content(changes.content) }
        return .sections(changes)
    }

    private static func sameContent(old: GridModel, oldFlat: Int, new: GridModel, newFlat: Int) -> Bool {
        switch (old.storage, new.storage) {
        case (.detailed(let before), .detailed(let after)):
            before[oldFlat] == after[newFlat]
        case (.lightweight(let before), .lightweight(let after)):
            before[oldFlat] == after[newFlat]
        default:
            false
        }
    }

    static func idsAscend(_ sections: [GridSection]) -> Bool {
        zip(sections, sections.dropFirst()).allSatisfy { $0.id < $1.id }
    }
}

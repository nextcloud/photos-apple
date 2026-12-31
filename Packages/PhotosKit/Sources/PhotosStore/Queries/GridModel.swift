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
    /// Range into `GridModel.items`.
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
/// A value type that is built off the main actor (`GridModel.init` is the expensive part) and handed to the
/// collection view as a whole; the collection view data sources only read ranges from it.
public struct GridModel: Sendable {
    public private(set) var items: [GridMedia]
    public private(set) var sections: [GridSection]
    public private(set) var sectioning: GridSectioning
    /// The month counts the timeline is completed with while the first sync runs; nil otherwise.
    public private(set) var skeleton: TimelineSkeleton?
    /// How the items were handed over: `.newestFirst` puts the newest photos at the bottom, where the grid opens.
    public let order: GridOrder
    private var indexById: [FileID: Int]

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
        self.items = display
        self.order = order
        self.sectioning = sectioning
        self.skeleton = skeleton
        sections = Self.makeSections(display, sectioning: sectioning, skeleton: skeleton, calendar: calendar)
        var index: [FileID: Int] = [:]
        index.reserveCapacity(display.count)
        for (position, item) in display.enumerated() where index[item.fileId] == nil { index[item.fileId] = position }
        indexById = index
    }

    /// The same items cut differently (zoom changed the granularity, the skeleton came or went): only the sections are
    /// rebuilt.
    public func resectioned(_ sectioning: GridSectioning, skeleton: TimelineSkeleton?, calendar: Calendar = .current) -> GridModel {
        guard sectioning != self.sectioning || skeleton != self.skeleton else { return self }
        var copy = self
        copy.sectioning = sectioning
        copy.skeleton = skeleton
        copy.sections = Self.makeSections(items, sectioning: sectioning, skeleton: skeleton, calendar: calendar)
        return copy
    }

    /// The same items cut differently, with the same skeleton.
    public func resectioned(_ sectioning: GridSectioning, calendar: Calendar = .current) -> GridModel {
        resectioned(sectioning, skeleton: skeleton, calendar: calendar)
    }

    static func makeSections(
        _ items: [GridMedia], sectioning: GridSectioning, skeleton: TimelineSkeleton?, calendar: Calendar
    ) -> [GridSection] {
        switch sectioning {
        case .flat:
            guard !items.isEmpty, let first = items.first else { return [] }
            return [GridSection(id: 0, kind: .flat, date: first.timestamp, startsMonth: false, year: nil, range: 0..<items.count)]
        case .timeline(let granularity):
            let months = TimelineSections.group(items, calendar: calendar) { $0.timestamp }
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
            return completed(sections, itemCount: items.count, skeleton: skeleton, granularity: granularity, calendar: calendar)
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

    public var isEmpty: Bool { items.isEmpty }
    /// The grid has something to show: items, or the skeleton's placeholder tiles.
    public var hasTiles: Bool { !sections.isEmpty }
    public var count: Int { items.count }
    public var hasHeaders: Bool { sectioning != .flat }

    /// File ids in display order (viewer context).
    public var ids: [FileID] { items.map(\.fileId) }

    public subscript(id: FileID) -> GridMedia? {
        indexById[id].map { items[$0] }
    }

    /// The item at a tile of a section; nil for its leading placeholder tiles (older photos not loaded yet).
    public func item(section: Int, item: Int) -> GridMedia? {
        guard sections.indices.contains(section) else { return nil }
        let range = sections[section].range
        let offset = item - sections[section].placeholders
        guard offset >= 0 else { return nil }
        let index = range.lowerBound + offset
        return index < range.upperBound ? items[index] : nil
    }

    /// Tiles of a section, placeholders included.
    public func numberOfItems(inSection section: Int) -> Int {
        sections.indices.contains(section) ? sections[section].tileCount : 0
    }

    /// Position of a flat index as (section, item), the item counting the section's leading placeholder tiles.
    public func position(ofIndex index: Int) -> (section: Int, item: Int)? {
        guard items.indices.contains(index), !sections.isEmpty else { return nil }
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

    /// The item's flat index in `items` (display order), nil when it is not in the grid.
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
        if old.items.count == items.count, old.sections == sections {
            var changed: Set<FileID> = []
            var same = true
            for index in items.indices {
                let before = old.items[index]
                let after = items[index]
                if before.fileId != after.fileId {
                    same = false
                    break
                }
                if before != after { changed.insert(after.fileId) }
            }
            if same { return changed.isEmpty ? .none : .content(changed) }
        }
        return sectionChange(from: old)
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
                        let previous = old.items[before.range.lowerBound + offset]
                        let next = items[after.range.lowerBound + offset]
                        if previous.fileId != next.fileId {
                            reload = true
                            break
                        }
                        if previous != next { content.append(next.fileId) }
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

    static func idsAscend(_ sections: [GridSection]) -> Bool {
        zip(sections, sections.dropFirst()).allSatisfy { $0.id < $1.id }
    }
}

// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import GRDB
import Testing

@testable import PhotosDomain
@testable import PhotosModel
@testable import PhotosStore

/// The store on large synthetic libraries (docs/PERFORMANCE.md): 200 000, 500 000 and 1 000 000 items, deterministic
/// (`SyntheticLibrary`). The measured numbers are printed as `PERF` lines and, with `PHOTOS_PERF_JSON` naming a file,
/// written there as JSON. Run it optimised:
///
///     cd Packages/PhotosKit
///     PHOTOS_PERFORMANCE_ITEMS=1000000 PHOTOS_PERF_JSON=/tmp/scale-1m.json \
///         swift test -c release -Xswiftc -enable-testing --filter ScaleBenchmarksTests
///
/// Skipped with `PHOTOS_SKIP_PERFORMANCE=1`. The budget assertions run in optimised builds only; a Debug run (the unit
/// test job on shared machines) checks the counts instead, since it is several times slower.
@Suite(
    .serialized, .tags(.performance),
    .enabled(if: ProcessInfo.processInfo.environment["PHOTOS_SKIP_PERFORMANCE"] == nil, "PHOTOS_SKIP_PERFORMANCE is set"))
struct ScaleBenchmarksTests {
    struct Stats: Sendable {
        let count: Int
        let minimum: Double
        let median: Double
        let maximum: Double
        let standardDeviation: Double
        let p95: Double
        let p99: Double
    }

    static func stats(_ samples: [Double]) -> Stats {
        let sorted = samples.sorted()
        let n = sorted.count
        let mean = sorted.reduce(0, +) / Double(max(n, 1))
        let variance = sorted.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(max(n, 1))
        func percentile(_ fraction: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            let index = min(n - 1, max(0, Int(ceil(fraction * Double(n))) - 1))
            return sorted[index]
        }
        func median(_ values: [Double]) -> Double {
            guard !values.isEmpty else { return 0 }
            let middle = values.count / 2
            return values.count % 2 == 0 ? (values[middle - 1] + values[middle]) / 2 : values[middle]
        }
        return Stats(
            count: n, minimum: sorted.first ?? 0, median: median(sorted), maximum: sorted.last ?? 0,
            standardDeviation: variance.squareRoot(), p95: percentile(0.95), p99: percentile(0.99))
    }

    static func maxResidentBytes() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return Double(usage.ru_maxrss)
    }

    @Test(.timeLimit(.minutes(30))) func storeAtScale() async throws {
        let count = Int(ProcessInfo.processInfo.environment["PHOTOS_PERFORMANCE_ITEMS"] ?? "") ?? 200_000
        var metrics: [(name: String, value: Double, unit: String, stats: Stats)] = []
        func record(_ name: String, _ samples: [Double], _ unit: String) {
            let result = Self.stats(samples)
            metrics.append((name, result.median, unit, result))
            print(
                "PERF [\(count)] \(name): median \(String(format: "%.2f", result.median)) \(unit) "
                    + "(min \(String(format: "%.2f", result.minimum)), max \(String(format: "%.2f", result.maximum)), "
                    + "sd \(String(format: "%.2f", result.standardDeviation)), "
                    + "p95 \(String(format: "%.2f", result.p95)), p99 \(String(format: "%.2f", result.p99)), n=\(result.count))")
        }
        func record(_ name: String, _ value: Double, _ unit: String) { record(name, [value], unit) }
        func measureStats<T>(_ name: String, unit: String = "ms", runs: Int = 5, _ body: () async throws -> T) async rethrows
            -> (value: T, median: Double)
        {
            var samples: [Double] = []
            samples.reserveCapacity(runs)
            var value: T!
            for _ in 0..<max(1, runs) {
                let began = ContinuousClock.now
                value = try await body()
                samples.append((ContinuousClock.now - began).milliseconds)
            }
            record(name, samples, unit)
            return (value, Self.stats(samples).median)
        }
        func measure<T>(_ name: String, unit: String = "ms", runs: Int = 5, _ body: () async throws -> T) async rethrows -> T {
            try await measureStats(name, unit: unit, runs: runs, body).value
        }
        #if DEBUG
            print("PERF [\(count)] build: debug (unoptimised)")
        #else
            print("PERF [\(count)] build: release")
        #endif

        // Initial index: the store's share of the initial sync, pages of 1000 as it delivers them.
        let (database, library, pages) = try SyntheticLibrary.makeDatabase(count: count)
        defer { SyntheticLibrary.remove(database) }
        let total = pages.reduce(0, +)
        record("initial index (store only)", total, "s")
        let tenth = max(pages.count / 10, 1)
        let firstPages = pages.prefix(tenth).reduce(0, +) / Double(tenth) * 1000
        let lastPages = pages.suffix(tenth).reduce(0, +) / Double(tenth) * 1000
        record("upsert 1000-row page, first tenth", firstPages, "ms")
        record("upsert 1000-row page, last tenth", lastPages, "ms")
        let collectionSeconds = try SyntheticLibrary.seedCollections(database, count: count)
        record("seed albums and tags", collectionSeconds, "s")
        let size = (try? FileManager.default.attributesOfItem(atPath: database.url.path(percentEncoded: false))[.size] as? Int64) ?? 0
        let bytesPerItem = Double(size) / Double(count)
        record("database bytes per asset (with search index)", bytesPerItem, "B")
        record("process max RSS after indexing", Self.maxResidentBytes(), "B")

        // Timeline: full grid rows against lightweight rows plus details of the tiles on screen.
        let grid = try await measure("timeline grid rows (gridItems(.all))") { try library.gridItems(.all) }
        #expect(grid.count > count * 9 / 10)
        // Historical distribution validation (P0.2): the dataset is not current-year heavy, spans a century, and every
        // visible asset is indexed once.
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(identifier: "UTC")!
        let years = Set(grid.compactMap { utcCalendar.dateComponents([.year], from: $0.timestamp).year })
        let newest = grid.first?.timestamp ?? Date(timeIntervalSince1970: 0)
        let oldest = grid.last?.timestamp ?? Date(timeIntervalSince1970: 0)
        let spanYears = newest.timeIntervalSince(oldest) / (365.25 * 86_400)
        let currentYear = utcCalendar.component(.year, from: newest)
        let currentYearCount = grid.filter { utcCalendar.component(.year, from: $0.timestamp) == currentYear }.count
        let currentYearShare = Double(currentYearCount) / Double(grid.count)
        let uniqueIndexed = Set(grid.map(\.fileId)).count
        print(
            "PERF [\(count)] historical validation: \(years.count) years, \(String(format: "%.1f", spanYears)) year span, "
                + "\(String(format: "%.1f", currentYearShare * 100)) % in \(currentYear), \(grid.count) visible eligible, \(uniqueIndexed) unique indexed"
        )
        #expect(years.count >= 100, "the dataset must cover multiple decades")
        #expect(spanYears > 100, "the dataset must include historical media")
        #expect(currentYearShare < 0.25, "the current year must not dominate the dataset")
        #expect(uniqueIndexed == grid.count, "each visible asset is indexed once")
        let indexedYears = try await library.years()
        #expect(indexedYears.count >= 100, "year navigation must cover the historical years")
        #expect(indexedYears.reduce(0) { $0 + $1.count } == grid.count, "every visible asset is counted in a year")
        let recentCutoff = Date(timeIntervalSince1970: SyntheticLibrary.newest - SyntheticLibrary.recentSpan)
        let entries = try await measure("timeline lightweight rows (timelineRows(.all))") { try await library.timelineRows(.all) }
        #expect(entries.count == grid.count)
        let middle = grid.count / 2
        let visible = Array(grid[middle..<min(middle + 200, grid.count)].map(\.fileId))
        _ = try await measure("grid details of 200 tiles (gridMedia)") { try await library.gridMedia(visible) }
        record("process max RSS after lightweight timeline", Self.maxResidentBytes(), "B")

        // Incremental updates on the lightweight model: content changes and one structural change. No condition
        // rebuilds the model; unrelated rows and section IDs are unchanged.
        let baseModel = GridModel(rows: entries, sectioning: .timeline(.day))
        let baseSections = baseModel.sections
        let baseIDs = baseModel.ids
        for batch in [1, 10, 100, 1000, 10_000] {
            let picks = stride(from: 0, to: entries.count, by: max(entries.count / batch, 1)).prefix(batch).map { index in
                var row = entries[index]
                row.isFavorite.toggle()
                return row
            }
            let (change, _) = await measureStats("incremental update: favourite x\(batch)", runs: batch >= 1000 ? 3 : 5) {
                let patched = baseModel.applyingPatch(upserted: picks, removed: [])
                return patched?.change
            }
            let expected: GridModel.Change = .content(Set(picks.map(\.fileId)))
            #expect(change == expected, "a favourite batch must be an in-place content change")
            let patched = baseModel.applyingPatch(upserted: picks, removed: [])
            #expect(patched?.model.sections == baseSections)
            #expect(patched?.model.ids == baseIDs)
        }
        let insert = TimelineRow(fileId: 9_000_001, timestamp: Date(timeIntervalSince1970: SyntheticLibrary.newest + 120))
        let remove = entries[entries.count / 2].fileId
        let (structuralChange, _) = await measureStats("incremental update: insert + remove", runs: 5) {
            baseModel.applyingPatch(upserted: [insert], removed: [remove])?.change
        }
        let patchedStructural = try #require(baseModel.applyingPatch(upserted: [insert], removed: [remove]))
        #expect(patchedStructural.model.count == baseModel.count)
        #expect(patchedStructural.model.row(id: insert.fileId) != nil)
        #expect(patchedStructural.model.row(id: remove) == nil)
        #expect(structuralChange != nil && structuralChange != GridModel.Change.none && structuralChange != .structure)

        // Search and the other read paths: historical items are present in text search and favourites too.
        let berlin = try await measure("search: text 'berlin'") { try await library.search(LibrarySearch(texts: ["berlin"])) }
        #expect(berlin.contains { $0.timestamp < recentCutoff }, "text search must include historical media")
        let month =
            Date(
                timeIntervalSince1970: SyntheticLibrary.newest - 400 * 86_400)..<Date(
                timeIntervalSince1970: SyntheticLibrary.newest - 370 * 86_400)
        _ = try await measure("search: one month") { try await library.search(LibrarySearch(dateRanges: [month])) }
        let favourites = try await measure("search: favourites") { try await library.search(LibrarySearch(favoritesOnly: true)) }
        #expect(favourites.contains { $0.timestamp < recentCutoff }, "favourites must include historical media")
        // The old full-materializing query, kept as the before/after comparison for the all-match worst case.
        let everything = try await measure("search: text 'photos' (matches every row)", runs: 1) {
            try await library.search(LibrarySearch(texts: ["photos"]))
        }
        #expect(everything.count == grid.count)

        // Paged search: first page latency separately from complete traversal, for matches of 1, 100, 1 000, 10 000,
        // 100 000 and the whole library. Page reads hand over lightweight rows only.
        let targets: [(label: String, term: String, expected: Int)] =
            count >= 200_000
            ? [
                ("1 match", "r14m000001", 1), ("100 matches", "r14m000100", 100), ("1000 matches", "r14m001000", 1_000),
                ("10000 matches", "r14m010000", 10_000),
                ("100000 matches", "r14m100000", 100_000), ("all rows", "photos", grid.count),
            ]
            : [("all rows", "photos", grid.count)]
        for target in targets {
            let search = LibrarySearch(texts: [target.term])
            let page = try await measureStats("search first page: \(target.label)", runs: 5) {
                try await library.searchPage(search, after: nil, limit: 200)
            }
            #expect(page.value.rows.count == min(200, target.expected))
            #expect(page.value.nextCursor != nil || target.expected <= 200)
            #if !DEBUG
                if target.label == "all rows" {
                    #expect(page.median <= 250, "broad search first page took \(page.median) ms")
                }
            #endif
            let countResult = try await measure("search count: \(target.label)", runs: 3) {
                try await library.searchCount(search)
            }
            #expect(countResult == target.expected)
            let traversed = try await measure("search full traversal: \(target.label)", runs: 1) {
                var cursor: LibrarySearchCursor?
                var total = 0
                repeat {
                    let next = try await library.searchPage(search, after: cursor, limit: 1_000)
                    total += next.rows.count
                    cursor = next.nextCursor
                } while cursor != nil
                return total
            }
            #expect(traversed == target.expected, "all matching results remain reachable")
        }
        record("process max RSS after search", Self.maxResidentBytes(), "B")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let now = Date(timeIntervalSince1970: SyntheticLibrary.newest + 366 * 86_400)
        _ = try await measure("memories: on this day, trips, year in review", runs: 1) {
            try await library.memories(now: now, calendar: calendar)
        }
        let selected = grid.map(\.fileId)
        _ = try await measure("select all: summary of the selection", runs: 1) {
            try await library.selectionSummary(selected)
        }
        let selectAll = try await measure("select all: predicate summary (all visible)", runs: 3) {
            try await library.selectionSummary()
        }
        #expect(selectAll.count == grid.count)
        let europe = MapRegion(minLatitude: 35, maxLatitude: 65, minLongitude: -25, maxLongitude: 30)
        let mapCells = try await measure("map cells: Europe") {
            try await library.mapCells(in: europe, cellLatitude: 3.75, cellLongitude: 6.9)
        }
        #expect(!mapCells.isEmpty, "the map must show cells for the geotagged historical media")
        record("process max RSS at end", Self.maxResidentBytes(), "B")

        #if !DEBUG
            // Release only: the page cost must not grow with the size of the index; the whole initial index stays within
            // the store's budget (200 s for 1 000 000 items, SPEC §10), and the index stays below 2 KiB per asset.
            #expect(total < 200 * Double(count) / 1_000_000 + 5, "initial index left the store's budget: \(total) s")
            #expect(lastPages < max(firstPages * 4, 250), "a page became more expensive with the library's size")
            #expect(bytesPerItem < 2048, "metadata storage is \(bytesPerItem) B per asset")
        #endif

        if let path = ProcessInfo.processInfo.environment["PHOTOS_PERF_JSON"], !path.isEmpty {
            let payload: [String: Any] = [
                "dataset":
                    "synthetic (SyntheticLibrary: ~125 years historical recent-skewed, JPEG/HEIC/PNG/RAW, 8 % videos, 4 % Live Photos, screenshots, Unicode names, missing metadata, varied aspect ratios, 3 % favourites, 50 % geotagged, 8 albums, 4 tags)",
                "items": count,
                "date": ISO8601DateFormatter().string(from: Date()),
                "processorCount": ProcessInfo.processInfo.processorCount,
                "memoryBytes": ProcessInfo.processInfo.physicalMemory,
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "iterations":
                    "5 runs per query (3 for batches >= 1000, 1 for complete traversals and initial index); statistics: min, median, max, population standard deviation, nearest-rank p95/p99",
                "metrics": metrics.map {
                    [
                        "name": $0.name, "value": $0.value, "unit": $0.unit, "samples": $0.stats.count,
                        "min": $0.stats.minimum, "median": $0.stats.median, "max": $0.stats.maximum,
                        "stddev": $0.stats.standardDeviation, "p95": $0.stats.p95, "p99": $0.stats.p99,
                    ] as [String: Any]
                },
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: path))
        }
    }
}

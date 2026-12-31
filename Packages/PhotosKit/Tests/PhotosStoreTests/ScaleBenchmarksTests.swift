// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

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
    @Test(.timeLimit(.minutes(30))) func storeAtScale() async throws {
        let count = Int(ProcessInfo.processInfo.environment["PHOTOS_PERFORMANCE_ITEMS"] ?? "") ?? 200_000
        var metrics: [(name: String, value: Double, unit: String)] = []
        func record(_ name: String, _ value: Double, _ unit: String) {
            metrics.append((name, value, unit))
            print("PERF [\(count)] \(name): \(String(format: "%.1f", value)) \(unit)")
        }
        func measure<T>(_ name: String, unit: String = "ms", runs: Int = 3, _ body: () async throws -> T) async rethrows -> T {
            var best = Double.infinity
            var value: T!
            for _ in 0..<runs {
                let began = ContinuousClock.now
                value = try await body()
                best = min(best, (ContinuousClock.now - began).milliseconds)
            }
            record(name, best, unit)
            return value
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
        let size = (try? FileManager.default.attributesOfItem(atPath: database.url.path(percentEncoded: false))[.size] as? Int64) ?? 0
        let bytesPerItem = Double(size) / Double(count)
        record("database bytes per asset (with search index)", bytesPerItem, "B")

        // Timeline: full grid rows (today's feed) against lightweight rows plus details of the tiles on screen.
        let grid = try await measure("timeline grid rows (gridItems(.all))") { try library.gridItems(.all) }
        #expect(grid.count > count * 9 / 10)
        let entries = try await measure("timeline lightweight rows (timelineRows(.all))") { try await library.timelineRows(.all) }
        #expect(entries.count == grid.count)
        let middle = grid.count / 2
        let visible = Array(grid[middle..<min(middle + 200, grid.count)].map(\.fileId))
        _ = try await measure("grid details of 200 tiles (gridMedia)") { try await library.gridMedia(visible) }

        // Search and the other read paths.
        _ = try await measure("search: text 'berlin'") { try await library.search(LibrarySearch(texts: ["berlin"])) }
        let month =
            Date(
                timeIntervalSince1970: SyntheticLibrary.newest - 400 * 86_400)..<Date(
                timeIntervalSince1970: SyntheticLibrary.newest - 370 * 86_400)
        _ = try await measure("search: one month") { try await library.search(LibrarySearch(dateRanges: [month])) }
        _ = try await measure("search: favourites") { try await library.search(LibrarySearch(favoritesOnly: true)) }
        _ = try await measure("search: text 'photos' (matches every row)", runs: 1) {
            try await library.search(LibrarySearch(texts: ["photos"]))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let now = Date(timeIntervalSince1970: SyntheticLibrary.newest + 366 * 86_400)
        _ = try await measure("memories: on this day, trips, year in review", runs: 1) {
            try await library.memories(now: now, calendar: calendar)
        }
        _ = try await measure("select all: summary of the selection", runs: 1) {
            try await library.selectionSummary(grid.map(\.fileId))
        }
        let europe = MapRegion(minLatitude: 35, maxLatitude: 65, minLongitude: -25, maxLongitude: 30)
        _ = try await measure("map cells: Europe") {
            try await library.mapCells(in: europe, cellLatitude: 3.75, cellLongitude: 6.9)
        }

        #if !DEBUG
            // Release only: the page cost must not grow with the size of the index; the whole initial index stays within
            // the store's budget (200 s for 1 000 000 items, SPEC §10), and the index stays below 2 KiB per asset.
            #expect(total < 200 * Double(count) / 1_000_000 + 5, "initial index left the store's budget: \(total) s")
            #expect(lastPages < max(firstPages * 4, 250), "a page became more expensive with the library's size")
            #expect(bytesPerItem < 2048, "metadata storage is \(bytesPerItem) B per asset")
        #endif

        if let path = ProcessInfo.processInfo.environment["PHOTOS_PERF_JSON"], !path.isEmpty {
            let payload: [String: Any] = [
                "dataset": "synthetic (SyntheticLibrary, 20 years, 8 % videos, 3 % favourites)",
                "items": count,
                "date": ISO8601DateFormatter().string(from: Date()),
                "processorCount": ProcessInfo.processInfo.processorCount,
                "memoryBytes": ProcessInfo.processInfo.physicalMemory,
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
                "metrics": metrics.map { ["name": $0.name, "value": $0.value, "unit": $0.unit] },
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: path))
        }
    }
}

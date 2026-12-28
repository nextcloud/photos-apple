// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Testing

@testable import PhotosDomain
@testable import PhotosModel
@testable import PhotosStore

/// What happens in the store after a small change of a 100 000-item library (SPEC §10): the timeline's update after one
/// favourite, and the aesthetics scores the zoom levels read. Skipped and sized like `LargeLibraryPerformanceTests`.
@Suite(
    .serialized, .tags(.performance),
    .enabled(if: ProcessInfo.processInfo.environment["PHOTOS_SKIP_PERFORMANCE"] == nil, "PHOTOS_SKIP_PERFORMANCE is set"))
struct StoreHotPathPerformanceTests {
    @Test(.timeLimit(.minutes(10))) func oneFavouriteReachesTheTimeline() async throws {
        let count = LargeLibraryPerformanceTests.itemCount
        let (database, library, _) = try SyntheticLibrary.makeDatabase(count: count)
        defer { SyntheticLibrary.remove(database) }
        var updates = library.observeGrid(.all, coalescing: .milliseconds(300)).makeAsyncIterator()
        let first = try #require(try await updates.next())
        #expect(first.count > count * 9 / 10)
        let target = first[first.count / 2].fileId
        var best = Double.infinity
        var expected = first[first.count / 2].isFavorite
        for _ in 0..<3 {
            // A quiet moment before each change: it is then fetched at once, not coalesced with the one before.
            try await Task.sleep(for: .seconds(6))
            expected.toggle()
            let value = expected
            let began = ContinuousClock.now
            try await database.writer.write { db in
                try db.execute(sql: "UPDATE media SET isFavorite = ? WHERE fileId = ?", arguments: [value, target])
            }
            let updated = try #require(try await updates.next())
            best = min(best, (ContinuousClock.now - began).milliseconds)
            #expect(updated[first.count / 2].isFavorite == value)
            #expect(updated.count == first.count)
        }
        print("PERF one favourite until the timeline of \(count) items is delivered: \(String(format: "%.1f", best)) ms")
        #expect(best < 3000)
    }

    @Test(.timeLimit(.minutes(10))) func aestheticsScoresOfTheZoomLevels() async throws {
        let database = try AccountDatabase.temporary()
        defer { SyntheticLibrary.remove(database) }
        let count = LargeLibraryPerformanceTests.itemCount / 2
        // As large as Vision's feature print (768 floats) and its sketch.
        let print = Data(repeating: 1, count: 3072)
        let sketch = Data(repeating: 1, count: 128)
        for start in stride(from: 0, to: count, by: 5000) {
            try await database.writer.write { db in
                for id in start..<min(start + 5000, count) {
                    try db.execute(
                        sql: """
                            INSERT INTO similarity(fileId, etag, print, sketch, quality, isUtility, indexedAt)
                            VALUES (?, 'e', ?, ?, 0.5, 0, 1)
                            """,
                        arguments: [id + 1, print, sketch])
                }
            }
        }
        let store = SimilarityStore(database: database)
        let scores = try await LargeLibraryPerformanceTests.measure("aesthetics scores of \(count) photos (SimilarityStore.qualities)") {
            try store.qualities()
        }
        #expect(scores.value.count == count)
        #expect(scores.milliseconds < 2000)
    }
}

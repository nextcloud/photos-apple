// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Testing

@testable import PhotosMedia
@testable import PhotosModel
@testable import PhotosStore

/// What a look for something to index costs when nothing new was cached: the Library asks every few minutes while it is
/// on screen (SPEC §15.5). Skipped with `PHOTOS_SKIP_PERFORMANCE` (see `LargeLibraryPerformanceTests`).
@Suite(
    .serialized, .disabled(if: TestEnvironment.isSimulator, TestEnvironment.noVision),
    .enabled(if: ProcessInfo.processInfo.environment["PHOTOS_SKIP_PERFORMANCE"] == nil, "PHOTOS_SKIP_PERFORMANCE is set"))
struct IndexerWalkPerformanceTests {
    @Test(.timeLimit(.minutes(10))) func aRunWithNothingNew() async throws {
        let count = Int(ProcessInfo.processInfo.environment["PHOTOS_PERFORMANCE_ITEMS"] ?? "") ?? 100_000
        let directory = FileManager.default.temporaryDirectory.appending(path: "photos-walk-\(UUID().uuidString)")
        let database = try AccountDatabase.temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = LibraryStore(database: database)
        for start in stride(from: 1, through: count, by: 5000) {
            try library.upsert(
                (start..<min(start + 5000, count + 1)).map {
                    MediaItem(fileId: FileID($0), path: "/Photos/\($0).jpg", mimeType: "image/jpeg", etag: "e\($0)")
                })
        }
        let cache = PreviewCache(directory: directory)
        let indexer = SimilarityIndexer(database: database, cache: cache)
        for name in ["first", "next"] {
            let began = ContinuousClock.now
            #expect(try await indexer.run(batchSize: 16) == 0)
            let elapsed = (ContinuousClock.now - began) / .milliseconds(1)
            print("PERF similar photos: \(name) look at \(count) photos without a cached preview: \(String(format: "%.1f", elapsed)) ms")
        }
    }
}

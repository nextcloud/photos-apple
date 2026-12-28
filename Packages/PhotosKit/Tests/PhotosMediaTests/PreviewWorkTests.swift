// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import PhotosMedia
@testable import PhotosModel
@testable import PhotosStore

/// Which photos the on-device indexers look at: the ones with a preview, and each preview once.
@Suite struct PreviewWorkTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: "photos-work-\(UUID().uuidString)")
    let cache: PreviewCache
    let database: AccountDatabase

    init() throws {
        cache = PreviewCache(directory: directory)
        database = try AccountDatabase.temporary()
        try LibraryStore(database: database).upsert(
            (FileID(1)...20).map { MediaItem(fileId: $0, path: "/\($0).jpg", mimeType: "image/jpeg", etag: "e\($0)") })
    }

    static func picture() -> CGImage {
        CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }

    func cachePreview(of id: FileID, etag: String? = nil, bucket: Int = 256) {
        cache.store(Self.picture(), fileId: id, etag: etag ?? "e\(id)", bucket: bucket)
    }

    /// What a run of the descriptions indexer looked at.
    func describe(stopAfter: Int = .max, failing: Set<Int> = []) async throws -> Int {
        let count = Mutex(0)
        return try await PhotoDescriptionIndexer(database: database, cache: cache).run(
            batchSize: 2, shouldContinue: { count.withLock { $0 } < stopAfter }
        ) { _ in
            let number = count.withLock { count in
                count += 1
                return count
            }
            if failing.contains(number) { throw CocoaError(.fileReadUnknown) }
            return .init(text: "A photo", language: "en", source: .vision)
        }
    }

    @Test func theFirstRunTakesWhatIsOnTheDiskAndLaterOnesWhatIsNew() async throws {
        for id: FileID in [1, 2, 3] { cachePreview(of: id) }
        // A new process: nobody has noted these previews.
        let relaunched = PreviewCache(directory: directory)
        #expect(relaunched.cachedFileIds() == [1, 2, 3])
        let indexer = PhotoDescriptionIndexer(database: database, cache: relaunched)
        let describe: @Sendable (CGImage) async throws -> PhotoDescriptionStore.Result = { _ in
            .init(text: "A photo", language: "en", source: .vision)
        }
        #expect(try await indexer.run(describe: describe) == 3)
        #expect(try await indexer.run(describe: describe) == 0)
        #expect(relaunched.work.take(.descriptions, 10) { [] }.isEmpty)
        relaunched.store(Self.picture(), fileId: 9, etag: "e9", bucket: 256)
        #expect(try await indexer.run(describe: describe) == 1)
        // The other indexers have not seen any of them.
        #expect(relaunched.work.take(.similar, 10) { relaunched.cachedFileIds() } == [9, 3, 2, 1])
    }

    @Test func whatARunDidNotGetToIsLeftForTheNext() async throws {
        for id: FileID in 1...6 { cachePreview(of: id) }
        #expect(try await describe(stopAfter: 2) == 2)
        #expect(try await describe() == 4)
        #expect(try await describe() == 0)
    }

    @Test func aFailureIsTriedAgain() async throws {
        for id: FileID in 1...3 { cachePreview(of: id) }
        #expect(try await describe(failing: [1]) == 2)
        #expect(try await describe() == 1)
    }

    @Test func turnedOnAgainEverythingIsLookedAtAgain() async throws {
        for id: FileID in 1...3 { cachePreview(of: id) }
        #expect(try await describe() == 3)
        try PhotoDescriptionStore(database: database).deleteAll()
        #expect(try await describe() == 0)
        cache.work.reset([.descriptions])
        #expect(try await describe() == 3)
    }

    @Test func aNewVersionOfAPhotoIsNew() async throws {
        cachePreview(of: 1)
        #expect(try await describe() == 1)
        try LibraryStore(database: database).upsert([MediaItem(fileId: 1, path: "/1.jpg", mimeType: "image/jpeg", etag: "n")])
        #expect(try await describe() == 0)
        cachePreview(of: 1, etag: "n")
        #expect(try await describe() == 1)
    }

    /// Two runs at the same time share the work.
    @Test func aPhotoIsTakenOnce() {
        let work = PreviewWork()
        for id: FileID in 1...6 { work.note(id, bucket: 256) }
        #expect(work.take(.faces, 4) { [] } == [6, 5, 4, 3])
        #expect(work.take(.faces, 4) { [] } == [2, 1])
        work.giveBack(.faces, [5])
        #expect(work.take(.faces, 4) { [] } == [5])
        work.park(.faces, 7)
        #expect(work.take(.faces, 4) { [] }.isEmpty)
        work.unpark(.faces)
        #expect(work.take(.faces, 4) { [] } == [7])
    }

    @Test func tooManyToRememberAreListedAgain() {
        let work = PreviewWork()
        _ = work.take(.similar, 1) { [] }
        for id in FileID(1)...FileID(PreviewWork.most + 1) { work.note(id, bucket: 256) }
        #expect(work.take(.similar, 10) { [3, 2] } == [3, 2])
    }

    /// A photo that shows a face waits for the preview large enough to compare it, without being looked at every time.
    @Test func aFaceWaitsForTheNetwork() async throws {
        cachePreview(of: 1)
        let detected = Mutex(0)
        let online = Mutex(false)
        let png = ImageDecoding.jpegData(Self.picture())
        let indexer = FaceIndexer(
            database: database, cache: cache, fetchPreview: { _, _ in online.withLock { $0 } ? png : nil }, analyze: { _ in [] },
            detect: { _ in
                detected.withLock { $0 += 1 }
                return true
            })
        #expect(try await indexer.run() == 0)
        #expect(try await indexer.run() == 0)
        #expect(detected.withLock { $0 } == 1)
        online.withLock { $0 = true }
        cache.work.unpark(.faces)
        #expect(try await indexer.run() == 1)
    }

    @Test func onlyLargePreviewsCountForTheBestShot() {
        cachePreview(of: 1, bucket: 256)
        #expect(cache.work.largePreviews == 0)
        cachePreview(of: 1, bucket: 1024)
        #expect(cache.work.largePreviews == 1)
    }
}

// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import PhotosModel
import Synchronization

/// The photos whose previews the on-device indexers have not looked at yet (SPEC §15.5, §16.2, §22.3).
///
/// The indexers work from cached previews. Asking the database again and again which photos are not analysed, and the
/// disk for a preview of each of them, walked the whole library every few minutes: most photos of a large library have
/// no preview on the device. Instead an indexer starts with the previews that are there when it runs for the first time,
/// and from then on gets the photos whose previews were cached since.
public final class PreviewWork: Sendable {
    public enum Consumer: CaseIterable, Sendable {
        case similar, faces, descriptions
    }

    private struct Queue {
        /// The previews that are on the device have to be listed (first run, or everything is to be done again).
        var needsListing = true
        /// From the listing, oldest first.
        var listed: [FileID] = []
        /// Cached since, or given back.
        var fresh: Set<FileID> = []
        /// Waiting for something other than a cached preview (`park`).
        var parked: Set<FileID> = []
    }

    private struct State {
        var queues: [Consumer: Queue] = Dictionary(uniqueKeysWithValues: Consumer.allCases.map { ($0, Queue()) })
        var largePreviews = 0
    }

    /// More than this many photos are not remembered one by one: the previews are listed again.
    static let most = 100_000

    private let state = Mutex(State())

    init() {}

    /// A preview of the photo is on the device now.
    func note(_ fileId: FileID, bucket: Int) {
        state.withLock { state in
            if bucket >= 1024 { state.largePreviews += 1 }
            for consumer in Consumer.allCases {
                state.queues[consumer]?.fresh.insert(fileId)
                if let count = state.queues[consumer]?.fresh.count, count > Self.most { state.queues[consumer] = Queue() }
            }
        }
    }

    /// Goes up with every preview of 1024 px or more that is cached (what the best shot of a series is chosen from).
    public var largePreviews: Int { state.withLock { $0.largePreviews } }

    /// Everything that has a preview is looked at again: what was worked out is gone, or the library was read anew.
    public func reset(_ consumers: [Consumer] = Consumer.allCases) {
        state.withLock { state in for consumer in consumers { state.queues[consumer] = Queue() } }
    }

    /// The next photos for an indexer, newest first (roughly: by descending file id), what was cached last before the
    /// rest. Empty when there is nothing to do. They are its own until it gives them back.
    /// - Parameter list: the photos with a preview on the device (`PreviewCache.cachedFileIds`).
    func take(_ consumer: Consumer, _ count: Int, list: () -> Set<FileID>) -> [FileID] {
        if state.withLock({ $0.queues[consumer]?.needsListing == true }) {
            let listed = list().sorted()
            state.withLock { state in
                guard state.queues[consumer]?.needsListing == true else { return }
                state.queues[consumer]?.needsListing = false
                state.queues[consumer]?.listed = listed
            }
        }
        return state.withLock { state in
            guard var queue = state.queues[consumer] else { return [] }
            defer { state.queues[consumer] = queue }
            if queue.fresh.count > count {
                let next = Array(queue.fresh.sorted(by: >).prefix(count))
                queue.fresh.subtract(next)
                return next
            }
            var next = queue.fresh
            queue.fresh = []
            while next.count < count, let id = queue.listed.popLast() { next.insert(id) }
            return next.sorted(by: >)
        }
    }

    func giveBack(_ consumer: Consumer, _ ids: some Sequence<FileID>) {
        state.withLock { state in state.queues[consumer]?.fresh.formUnion(ids) }
    }

    /// Sets a photo aside until `unpark` (or until another preview of it is cached).
    func park(_ consumer: Consumer, _ id: FileID) {
        state.withLock { state in _ = state.queues[consumer]?.parked.insert(id) }
    }

    /// What the photos set aside were waiting for may be there now.
    public func unpark(_ consumer: Consumer) {
        state.withLock { state in
            let parked = state.queues[consumer]?.parked ?? []
            state.queues[consumer]?.fresh.formUnion(parked)
            state.queues[consumer]?.parked = []
        }
    }
}

/// One run of an indexer over its open photos.
struct PreviewWalk<Candidate: Sendable> {
    /// How many photos are taken at a time. Two runs of an indexer (the Library's trickle and a screen the user waits at)
    /// share the work instead of doing it twice.
    static var step: Int { 500 }

    private let consumer: PreviewWork.Consumer
    private let cache: PreviewCache
    private let fileId: (Candidate) -> FileID
    /// Which of these photos the indexer has not analysed in their current version, newest first.
    private let candidates: ([FileID]) throws -> [Candidate]
    private var open: [Candidate] = []
    /// Taken from the queue and not done.
    private var taken: Set<FileID> = []

    init(
        _ consumer: PreviewWork.Consumer, cache: PreviewCache, fileId: @escaping (Candidate) -> FileID,
        candidates: @escaping ([FileID]) throws -> [Candidate]
    ) {
        self.consumer = consumer
        self.cache = cache
        self.fileId = fileId
        self.candidates = candidates
    }

    /// The next photos to look at; empty at the end.
    mutating func next(_ count: Int) throws -> [Candidate] {
        while open.isEmpty {
            let ids = cache.work.take(consumer, Self.step) { cache.cachedFileIds() }
            guard !ids.isEmpty else { return [] }
            taken.formUnion(ids)
            open = try candidates(ids)
            taken.subtract(Set(ids).subtracting(open.map(fileId)))
        }
        let batch = Array(open.prefix(count))
        open.removeFirst(batch.count)
        return batch
    }

    /// The photo was looked at, or has no preview that can be used: another one that is cached queues it again.
    mutating func done(_ candidate: Candidate) { taken.remove(fileId(candidate)) }

    /// The photo cannot be done with what is on the device: not asked again until `PreviewWork.unpark`.
    mutating func park(_ candidate: Candidate) {
        done(candidate)
        cache.work.park(consumer, fileId(candidate))
    }

    /// What was not done is for the next run.
    mutating func finish() {
        cache.work.giveBack(consumer, taken)
        taken = []
        open = []
    }
}

extension PreviewCache {
    /// The photos with a preview on the disk, from the names of the files (no database, no file attributes).
    func cachedFileIds() -> Set<FileID> {
        let manager = FileManager.default
        var result: Set<FileID> = []
        for shard in (try? manager.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        where !shard.isEmpty && shard.count <= 2 && shard.allSatisfy(\.isNumber) {
            let folder = directory.appending(path: shard).path(percentEncoded: false)
            for name in (try? manager.contentsOfDirectory(atPath: folder)) ?? [] {
                if let id = FileID(name.prefix { $0 != "-" }) { result.insert(id) }
            }
        }
        return result
    }
}

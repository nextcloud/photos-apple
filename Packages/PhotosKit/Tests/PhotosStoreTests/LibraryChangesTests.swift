// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import GRDB
import Synchronization
import Testing

@testable import PhotosModel
@testable import PhotosStore

/// What the store does after a small change: only the rows that changed are read again, with the result of a full read.
@Suite(.timeLimit(.minutes(5))) struct LibraryChangesTests {
    let database: AccountDatabase
    let library: LibraryStore

    init() throws {
        database = try AccountDatabase.temporary()
        library = LibraryStore(database: database)
    }

    static func item(_ id: FileID, _ generator: inout SyntheticLibrary.Generator) -> MediaItem {
        var item = MediaItem(
            fileId: id, path: "/Photos/\(["2025", "2026", "Scans"][generator.int(3)])/\(id).jpg",
            mimeType: generator.int(5) == 0 ? "video/mp4" : "image/jpeg", etag: "e\(generator.int(1000))")
        // Few different times, so that many photos have the same one and only the id orders them.
        item.capturedAt = Date(timeIntervalSince1970: Double(1_700_000_000 + generator.int(40) * 1000))
        item.isFavorite = generator.int(4) == 0
        item.isArchived = generator.int(8) == 0
        return item
    }

    /// Random changes of every kind; after each the patched rows equal what the query gives.
    @Test(arguments: [MediaFilter.all, .videos, .favorites, .archived, .album("own:Trip")])
    func patchedRowsEqualAFullRead(_ filter: MediaFilter) async throws {
        var generator = SyntheticLibrary.Generator(state: 42)
        let excluded = ["/Photos/Scans"]
        let items = (FileID(1)...300).map { Self.item($0, &generator) }
        try await database.writer.write { db in
            for item in items { try item.insert(db) }
            try db.execute(sql: "INSERT INTO album(id, kind, name, title) VALUES ('own:Trip', 'own', 'Trip', 'Trip')")
            for id in stride(from: 1, to: 300, by: 3) {
                try db.execute(
                    sql: "INSERT INTO albumItem(albumId, fileId, childName) VALUES ('own:Trip', ?, 'x')", arguments: [id])
            }
        }
        let (sql, arguments) = LibraryStore.sql(for: filter, excludedPrefixes: excluded)
        let region = try await database.writer.read { db in
            try SQLRequest<Row>(sql: sql, arguments: arguments).databaseRegion(db)
        }
        let signals = Mutex(0)
        let observer = RowChangeObserver(region: region) { signals.withLock { $0 += 1 } }
        database.writer.add(transactionObserver: observer)
        var rows = try library.gridItems(filter, excludedFolders: excluded)
        #expect(!rows.isEmpty)
        var patches = 0
        for _ in 0..<150 {
            var changes: [(Int, MediaItem)] = []
            for _ in 0...generator.int(4) {
                changes.append((generator.int(6), Self.item(FileID(1 + generator.int(320)), &generator)))
            }
            let written = changes
            try await database.writer.write { db in
                for (kind, item) in written {
                    switch kind {
                    case 0: try db.execute(sql: "DELETE FROM media WHERE fileId = ?", arguments: [item.fileId])
                    case 1, 2: try item.save(db)
                    case 3: try db.execute(sql: "UPDATE media SET isFavorite = NOT isFavorite WHERE fileId = ?", arguments: [item.fileId])
                    case 4: try db.execute(sql: "UPDATE media SET isArchived = NOT isArchived WHERE fileId = ?", arguments: [item.fileId])
                    default: try db.execute(sql: "UPDATE media SET path = ? WHERE fileId = ?", arguments: [item.path, item.fileId])
                    }
                }
            }
            switch observer.take() {
            case .none: break
            case .everything: Issue.record("read as a whole for \(written.count) photos")
            case .media(let ids):
                let (sql, arguments) = LibraryStore.sql(for: filter, excludedPrefixes: excluded, among: ids)
                let current = try await database.writer.read { db in try LibraryStore.fetchGrid(db, sql: sql, arguments: arguments) }
                if let patched = RowPatch.apply(rows, changed: ids, current: current) {
                    rows = patched
                    patches += 1
                }
            }
            #expect(rows == (try library.gridItems(filter, excludedFolders: excluded)))
        }
        #expect(patches > 20)
        #expect(signals.withLock { $0 } > 0)
        database.writer.remove(transactionObserver: observer)
    }

    /// Another table of the query changed (the album's photos), or very many rows: the whole query is read.
    @Test func otherChangesReadEverything() async throws {
        try await database.writer.write { db in
            try db.execute(sql: "INSERT INTO album(id, kind, name, title) VALUES ('own:Trip', 'own', 'Trip', 'Trip')")
        }
        let (sql, arguments) = LibraryStore.sql(for: .album("own:Trip"), excludedPrefixes: [])
        let region = try await database.writer.read { db in try SQLRequest<Row>(sql: sql, arguments: arguments).databaseRegion(db) }
        let observer = RowChangeObserver(region: region) {}
        database.writer.add(transactionObserver: observer)
        try await database.writer.write { db in
            try db.execute(sql: "INSERT INTO albumItem(albumId, fileId, childName) VALUES ('own:Trip', 1, 'x')")
        }
        #expect(observer.take() == .everything)
        #expect(observer.take() == .none)
        // A new photo writes the search index in its trigger: that is no other table of the query.
        try library.upsert([MediaItem(fileId: 1, path: "/1.jpg", mimeType: "image/jpeg", etag: "e")])
        #expect(observer.take() == .media([1]))
        // Rolled back: nothing happened.
        try? await database.writer.write { db in
            try db.execute(sql: "UPDATE media SET isFavorite = 1")
            throw CancellationError()
        }
        #expect(observer.take() == .none)
        try library.upsert(
            (FileID(1)...FileID(RowChangeObserver.most + 5)).map {
                MediaItem(fileId: $0, path: "/\($0).jpg", mimeType: "image/jpeg", etag: "n")
            })
        #expect(observer.take() == .everything)
        database.writer.remove(transactionObserver: observer)
    }

    /// The observation as the grid uses it: a favourite, an album change and a rating all arrive.
    @Test func observedGridFollowsEveryChange() async throws {
        try library.upsert((FileID(1)...5).map { MediaItem(fileId: $0, path: "/\($0).jpg", mimeType: "image/jpeg", etag: "e") })
        var values = library.observeGrid(.favorites, coalescing: .milliseconds(1)).makeAsyncIterator()
        #expect(try await values.next() == [])
        try await database.writer.write { db in try db.execute(sql: "UPDATE media SET isFavorite = 1 WHERE fileId = 3") }
        #expect(try await values.next()?.map(\.fileId) == [3])
        try await database.writer.write { db in try db.execute(sql: "UPDATE media SET isFavorite = 1 WHERE fileId IN (1, 5)") }
        #expect(try await values.next()?.map(\.fileId) == [5, 3, 1])
        try await database.writer.write { db in try db.execute(sql: "DELETE FROM media") }
        #expect(try await values.next() == [])
    }

    // MARK: Library revision

    @Test func theRevisionChangesWithThePhotosOnly() throws {
        let before = database.libraryRevision
        try library.upsert([MediaItem(fileId: 1, path: "/1.jpg", mimeType: "image/jpeg", etag: "e")])
        #expect(database.libraryRevision == before + 1)
        // A sync that finds nothing new writes its own notes, and the same rows again.
        try database.setSyncValue("lastDeltaSync", "1")
        try library.upsert([MediaItem(fileId: 1, path: "/1.jpg", mimeType: "image/jpeg", etag: "e")])
        #expect(database.libraryRevision == before + 1)
        try database.writer.write { db in
            try db.execute(sql: "INSERT INTO person(name) VALUES ('Ada')")
            try db.execute(sql: "INSERT INTO personItem(person, detectionId, fileId, childName) VALUES ('Ada', 1, 1, 'x')")
        }
        #expect(database.libraryRevision == before + 2)
        database.noteExternalChanges()
        #expect(database.libraryRevision == before + 3)
    }

    // MARK: Aesthetics scores

    @Test func scoresAreReadFromTheirIndexAlone() throws {
        let plan = try database.writer.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN \(SimilarityStore.qualitiesSQL)").map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.contains("COVERING INDEX similarity_quality") }, "\(plan)")
    }
}

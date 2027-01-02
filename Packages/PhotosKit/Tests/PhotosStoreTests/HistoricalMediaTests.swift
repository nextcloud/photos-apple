// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation
import PhotosDomain
import Synchronization
import Testing

@testable import PhotosModel
@testable import PhotosNetworking
@testable import PhotosStore

/// P0.2/P0.3: historical media from 1900 to today, missing/invalid dates, interruptions during capture paging and
/// during the reconcile walk, and every read path (timeline, years, search, albums, favourites, memories, map).
@Suite(.serialized, .timeLimit(.minutes(5))) struct HistoricalMediaTests {
    var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func unix(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, _ second: Int = 0) -> Double {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return calendar.date(from: components)!.timeIntervalSince1970
    }

    func features() -> ServerFeatures {
        ServerFeatures(serverVersion: ServerVersion(major: 36), enabled: [.captions])
    }

    func makeEngine(
        _ server: FakeDAVServer, database: AccountDatabase, initialPageSize: Int = 6, reconcilePageSize: Int = 5
    ) -> SyncEngine {
        SyncEngine(
            api: server.api, database: database, features: features(), reconcileInterval: 0,
            initialPageSize: initialPageSize, reconcilePageSize: reconcilePageSize)
    }

    /// Representative historical fixtures: 1900 ... 2026, photos/videos/RAW/HEIC/PNG/scans, missing EXIF dates,
    /// identical timestamps, recently uploaded old captures, midnight/time-zone boundaries, old geotagged photos.
    func historicalFiles() -> [FakeDAVServer.File] {
        var files: [FakeDAVServer.File] = []
        func add(
            _ id: Int64, _ path: String, captured: Double?, modified: Double? = nil, uploaded: Double? = nil,
            mime: String = "image/jpeg", favorite: Bool = false, latitude: Double? = nil, longitude: Double? = nil
        ) {
            files.append(
                FakeDAVServer.File(
                    id: id, path: path, etag: "e\(id)", modified: modified ?? captured ?? unix(2005, 5, 5),
                    captured: captured, uploaded: uploaded, favorite: favorite, mime: mime, latitude: latitude, longitude: longitude))
        }
        add(
            1, "/Photos/1900/scan-1900.jpg", captured: unix(1900, 1, 1, 0, 0, 0), modified: unix(2026, 1, 2), favorite: true,
            latitude: 48.2, longitude: 16.3)
        add(2, "/Photos/1950/scan-1950.png", captured: unix(1950, 6, 15), modified: unix(2026, 1, 2), mime: "image/png")
        add(3, "/Photos/1970/epoch.jpg", captured: 0, modified: unix(2026, 1, 2))
        add(4, "/Photos/1990/clip-1990.mp4", captured: unix(1990, 7, 4), modified: unix(2026, 1, 2), mime: "video/mp4")
        add(5, "/Photos/1995/no-exif.heic", captured: nil, modified: unix(1995, 5, 5), mime: "image/heic")
        add(6, "/Photos/2000/leap-2000.heic", captured: unix(2000, 2, 29), modified: unix(2026, 1, 2), mime: "image/heic")
        add(
            7, "/Photos/2004/uploaded-recent.jpg", captured: unix(2004, 3, 3), modified: unix(2026, 12, 30),
            uploaded: unix(2026, 12, 30))
        add(8, "/Photos/2005/no-exif-old.jpg", captured: nil, modified: unix(2005, 5, 5))
        add(9, "/Photos/2010/raw-2010.dng", captured: unix(2010, 6, 15), modified: unix(2026, 1, 2), mime: "image/x-dcraw")
        add(10, "/Photos/2015/group-1.jpg", captured: unix(2015, 8, 8, 8, 8, 8), modified: unix(2026, 1, 2))
        add(11, "/Photos/2015/group-2.jpg", captured: unix(2015, 8, 8, 8, 8, 8), modified: unix(2026, 1, 2))
        add(12, "/Photos/2015/group-3.jpg", captured: unix(2015, 8, 8, 8, 8, 8), modified: unix(2026, 1, 2))
        add(13, "/Photos/2015/newyears-eve.jpg", captured: unix(2015, 12, 31), modified: unix(2026, 1, 2))
        add(14, "/Photos/2018/no-exif-2018.png", captured: nil, modified: unix(2018, 8, 8), mime: "image/png")
        add(15, "/Photos/2020/photo-2020.heic", captured: unix(2020, 1, 15), modified: unix(2026, 1, 2), mime: "image/heic")
        add(
            16, "/Photos/2024/leap-2024.dng", captured: unix(2024, 2, 29), modified: unix(2026, 1, 2), mime: "image/x-dcraw",
            latitude: 52.5, longitude: 13.4)
        add(17, "/Photos/2025/last-second.jpg", captured: unix(2025, 12, 31, 23, 59, 59), modified: unix(2026, 1, 2))
        add(18, "/Photos/2026/new-year.jpg", captured: unix(2026, 1, 1, 0, 0, 0), modified: unix(2026, 1, 2))
        add(19, "/Photos/2026/today.jpg", captured: unix(2026, 12, 31), modified: unix(2026, 12, 31))
        add(20, "/Photos/2010/clip-2010.mp4", captured: unix(2010, 7, 4), modified: unix(2026, 1, 2), mime: "video/mp4")
        let fillerYears = [1905, 1935, 1962, 1985, 1998, 2008, 2012, 2022]
        for (index, year) in fillerYears.enumerated() {
            let id = Int64(21 + index)
            let video = index % 2 == 1
            add(
                id, "/Photos/\(year)/filler-\(year).\(video ? "mp4" : "jpg")", captured: unix(year, 6, 15),
                modified: unix(2026, 1, 2), mime: video ? "video/mp4" : "image/jpeg")
        }
        return files
    }

    // MARK: P0.2 full pipeline

    @Test func historicalMediaFrom1900ToTodayIsIndexedAndReachableInEveryView() async throws {
        let server = FakeDAVServer()
        let database = try AccountDatabase.temporary()
        defer { SyntheticLibrary.remove(database) }
        let library = LibraryStore(database: database)
        let files = historicalFiles()
        for file in files { server.put(file) }
        let engine = makeEngine(server, database: database)
        await engine.sync()

        // Every eligible server-side asset is indexed exactly once; none is filtered by date.
        let eligible = files.count
        let grid = try library.gridItems(.all)
        #expect(grid.count == eligible)
        #expect(Set(grid.map(\.fileId)).count == eligible)
        #expect(Set(grid.map(\.fileId)) == Set(files.map(\.id)))
        #expect(try database.syncValue(SyncEngine.Key.initialComplete) == "1")
        #expect(try database.syncValue(SyncEngine.Key.initialCaptureDone) == nil)
        #expect(try database.syncValue(SyncEngine.Key.reconcileWalk) == nil)

        // Counters: capture paging delivered the 25 items with a capture date, the reconcile walk fetched the 3 items
        // without one by id. No item was skipped or lost.
        let diagnostics = try SyncDiagnostics.read(from: database)
        #expect(diagnostics.initialComplete)
        #expect(diagnostics.retrieved == eligible)
        #expect(diagnostics.persisted == eligible)
        #expect(diagnostics.skipped == 0)
        #expect(diagnostics.oldestIndexed == Date(timeIntervalSince1970: unix(1900, 1, 1, 0, 0, 0)))
        #expect(diagnostics.newestIndexed == Date(timeIntervalSince1970: unix(2026, 12, 31)))

        // Date handling: capture dates are preserved, invalid/missing capture falls back to modification only for
        // display (`timestamp`), and capture/modification/upload stay distinct fields.
        let first = try #require(try library.item(1))
        #expect(first.capturedAt == Date(timeIntervalSince1970: unix(1900, 1, 1, 0, 0, 0)))
        #expect(first.modifiedAt == Date(timeIntervalSince1970: unix(2026, 1, 2)))
        let epoch = try #require(try library.item(3))
        #expect(epoch.capturedAt == Date(timeIntervalSince1970: 0))
        #expect(epoch.timestamp == Date(timeIntervalSince1970: 0))
        let oldUpload = try #require(try library.item(7))
        #expect(oldUpload.capturedAt == Date(timeIntervalSince1970: unix(2004, 3, 3)))
        #expect(oldUpload.uploadedAt == Date(timeIntervalSince1970: unix(2026, 12, 30)))
        #expect(oldUpload.timestamp == Date(timeIntervalSince1970: unix(2004, 3, 3)))
        for id: FileID in [5, 8, 14] {
            let item = try #require(try library.item(id))
            #expect(item.capturedAt == nil)
            #expect(item.timestamp == item.modifiedAt)
        }
        #expect(try library.item(5)?.timestamp == Date(timeIntervalSince1970: unix(1995, 5, 5)))
        #expect(try library.item(8)?.timestamp == Date(timeIntervalSince1970: unix(2005, 5, 5)))
        #expect(try library.item(14)?.timestamp == Date(timeIntervalSince1970: unix(2018, 8, 8)))

        // Timeline grouping in UTC: all required years, month/day boundaries and identical timestamps.
        let timestamps = grid.map(\.timestamp)
        let months = TimelineSections.group(timestamps: timestamps, calendar: utc)
        let monthIds = Set(months.map(\.id))
        for required in [190001, 195006, 197001, 199007, 200002, 201006, 202001, 202402, 202512, 202601, 202612] {
            #expect(monthIds.contains(required), "month \(required) missing")
        }
        let groupMonth = try #require(months.first { $0.id == 201508 })
        let groupDay = try #require(groupMonth.days.first { $0.id == 20150808 })
        #expect(groupDay.range.count == 3, "three identical timestamps share one day")
        let yearSections = TimelineSections.sections(of: months, granularity: .year)
        let sectionYears = Set(yearSections.map(\.id))
        for year in [1900, 1950, 1970, 1990, 2000, 2010, 2020, 2024, 2025, 2026] {
            #expect(sectionYears.contains(year), "year \(year) missing")
        }

        // Time zone boundaries: the same instant is in different years/days depending on the local calendar.
        let lastSecond = Date(timeIntervalSince1970: unix(2025, 12, 31, 23, 59, 59))
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = TimeZone(identifier: "America/New_York")!
        #expect(TimelineSections.group(timestamps: [lastSecond], calendar: utc).first?.id == 202512)
        #expect(TimelineSections.group(timestamps: [lastSecond], calendar: berlin).first?.id == 202601)
        #expect(TimelineSections.group(timestamps: [lastSecond], calendar: newYork).first?.id == 202512)
        let midnight = Date(timeIntervalSince1970: unix(2026, 1, 1, 0, 0, 0))
        #expect(TimelineSections.group(timestamps: [midnight], calendar: utc).first?.days.first?.id == 20260101)
        #expect(TimelineSections.group(timestamps: [midnight], calendar: newYork).first?.days.first?.id == 20251231)
        // DST transition (Europe/Berlin, 2026-03-29): two instants an hour apart stay on the same local day.
        let dstBefore = Date(timeIntervalSince1970: unix(2026, 3, 29, 0, 30))
        let dstAfter = Date(timeIntervalSince1970: unix(2026, 3, 29, 1, 30))
        let dstSections = TimelineSections.sections(
            of: TimelineSections.group(timestamps: [dstBefore, dstAfter], calendar: berlin), granularity: .day)
        #expect(dstSections.count == 1)
        #expect(dstSections.first?.id == 20260329)

        // Years in the store (device local time zone): every fixture year appears and all items are counted once.
        let years = try await library.years()
        #expect(years.reduce(0) { $0 + $1.count } == eligible)
        for year in [1950, 1990, 2000, 2010, 2015, 2020, 2024, 2026] { #expect(years.map(\.year).contains(year)) }

        // Search includes historical media by text, folder, date range and media type.
        #expect(try await library.search(LibrarySearch(texts: ["1900"])).map(\.fileId) == [1])
        #expect(Set(try await library.search(LibrarySearch(texts: ["scan"])).map(\.fileId)) == [1, 2])
        let boundaryRange =
            Date(timeIntervalSince1970: unix(2025, 12, 31, 0, 0, 0))..<Date(timeIntervalSince1970: unix(2026, 1, 2, 0, 0, 0))
        let boundaryHits = Set(try await library.search(LibrarySearch(dateRanges: [boundaryRange])).map(\.fileId))
        #expect(boundaryHits.isSuperset(of: [17, 18]))
        let videoHits = Set(try await library.search(LibrarySearch(videosOnly: true)).map(\.fileId))
        #expect(videoHits.isSuperset(of: [4, 20]))

        // Favourites include historical media.
        #expect(try await library.search(LibrarySearch(favoritesOnly: true)).map(\.fileId) == [1])
        #expect(try library.gridItems(.favorites).map(\.fileId) == [1])

        // Albums include historical media.
        let collections = CollectionStore(database: database)
        let album = Album(kind: .own, name: "Family", title: "Family")
        try collections.upsertAlbum(album)
        let historicalItems = try library.items([1, 9])
        let children = [historicalItems[1], historicalItems[9]].compactMap { item -> MediaParser.CollectionChild? in
            guard let item else { return nil }
            return MediaParser.CollectionChild(
                item: item, childName: "\(item.fileId)-\(item.name)", origin: "user", ownerPath: item.path)
        }
        try collections.replaceAlbumContent(albumId: album.id, children: children)
        let albumIds = Set(try await library.search(LibrarySearch(albumIds: [album.id])).map(\.fileId))
        #expect(albumIds == [1, 9])
        #expect(Set(try library.gridItems(.album(album.id)).map(\.fileId)) == [1, 9])

        // Memories: on this day includes historical years (2025 and 2015 here).
        let now = Date(timeIntervalSince1970: unix(2026, 12, 31))
        let memories = try await library.memories(onlyOnThisDay: true, now: now, calendar: utc)
        let oneYearAgo = try #require(memories.onThisDay.first { $0.kind == .yearsAgo(1) })
        #expect(oneYearAgo.items.contains(17))
        let elevenYearsAgo = try #require(memories.onThisDay.first { $0.kind == .yearsAgo(11) })
        #expect(elevenYearsAgo.items.contains(13))

        // Map views include historical geotagged media (1900 and 2024).
        let region = MapRegion(minLatitude: -90, maxLatitude: 90, minLongitude: -180, maxLongitude: 180)
        let cells = try await library.mapCells(in: region, cellLatitude: 45, cellLongitude: 45)
        #expect(cells.reduce(0) { $0 + $1.count } == 2)
        let overview = try #require(try await library.mapOverview())
        #expect(overview.oldest == Date(timeIntervalSince1970: unix(1900, 1, 1, 0, 0, 0)))
        #expect(overview.newest == Date(timeIntervalSince1970: unix(2024, 2, 29)))
        let mapItems = try await library.mapItems(in: region)
        #expect(Set(mapItems.map(\.fileId)) == [1, 16])

        // Original media URL and preview availability for the oldest item (network loading itself needs a real server).
        let oldest = try #require(try library.item(1))
        #expect(oldest.hasPreview)
        #expect(server.connection.originalURL(path: oldest.path).path().hasSuffix("/Photos/1900/scan-1900.jpg"))
        #expect(!oldest.etag.isEmpty)
    }

    /// Interruption during capture paging: the cursor is stored only after the page wrote its rows, and the next
    /// process resumes from that cursor instead of starting over.
    @Test func capturePagingInterruptionResumesFromPersistedCheckpoint() async throws {
        let server = FakeDAVServer()
        let database = try AccountDatabase.temporary()
        defer { SyntheticLibrary.remove(database) }
        let library = LibraryStore(database: database)
        var files: [FakeDAVServer.File] = []
        var capturedCount = 0
        for index in 0..<15 {
            let id = Int64(index + 1)
            let year = 1990 + index
            if index < 4 {
                // Old items without a capture date: only the reconcile walk reaches them.
                files.append(
                    FakeDAVServer.File(
                        id: id, path: "/Photos/\(year)/no-exif-\(id).jpg", etag: "e\(id)", modified: unix(year, 4, 4),
                        captured: nil))
            } else {
                capturedCount += 1
                files.append(
                    FakeDAVServer.File(
                        id: id, path: "/Photos/\(year)/photo-\(id).jpg", etag: "e\(id)", modified: unix(2026, 1, 2),
                        captured: unix(year, 6, 15)))
            }
        }
        for file in files { server.put(file) }
        let engine = makeEngine(server, database: database, initialPageSize: 4, reconcilePageSize: 4)

        // The first capture page and its boundary completion succeed; the next capture page fails offline.
        let captureRequests = Mutex(0)
        server.afterResponse.withLock {
            $0 = { request, state in
                guard request.kind == .indexByCapture else { return }
                let count = captureRequests.withLock {
                    $0 += 1; return $0
                }
                if count == 2 { state.offline = true }
            }
        }
        await engine.sync()

        #expect(try library.count() == 4, "only the page that was persisted before the interruption is stored")
        #expect(try database.syncValue(SyncEngine.Key.initialComplete) == nil)
        #expect(try database.syncValue(SyncEngine.Key.initialCaptureDone) == nil)
        let savedCursor = try #require(try database.syncValue(SyncEngine.Key.initialCursor))
        #expect(Double(savedCursor) != nil)
        let interrupted = try SyncDiagnostics.read(from: database)
        #expect(interrupted.failedBatches == 1)
        #expect(interrupted.lastFailure == "offline")
        #expect(interrupted.retrieved == 4)
        #expect(interrupted.persisted == 4)
        #expect(interrupted.isBackfillActive)
        #expect(interrupted.backfillCursor == savedCursor)
        #expect(try library.item(15) != nil, "the newest item was in the persisted first page")

        // Restart: a new engine on the same database resumes below the saved cursor.
        server.afterResponse.withLock { $0 = nil }
        server.setOffline(false)
        server.clearRequests()
        let resumed = makeEngine(server, database: database, initialPageSize: 4, reconcilePageSize: 4)
        await resumed.sync()

        let firstCapturePage = try #require(server.requests(.indexByCapture).first { !$0.body.contains("<d:gte>") })
        #expect(firstCapturePage.body.contains("<d:lt>"), "resumed below the stored cursor, not from the newest")
        #expect(try library.count() == files.count)
        #expect(Set(try library.gridItems(.all).map(\.fileId)) == Set(files.map(\.id)))
        #expect(try database.syncValue(SyncEngine.Key.initialComplete) == "1")
        #expect(try database.syncValue(SyncEngine.Key.initialCaptureDone) == nil)
        #expect(try database.syncValue(SyncEngine.Key.initialCursor) == nil)
        let finished = try SyncDiagnostics.read(from: database)
        #expect(finished.initialComplete)
        #expect(finished.retrieved == files.count)
        #expect(finished.persisted == files.count)
        #expect(finished.skipped == 0)
        #expect(capturedCount == 11)
    }

    /// Interruption by HTTP 401 during initial capture paging: only the persisted page and its cursor remain. After the
    /// credential is accepted again, the next engine resumes below the cursor and indexes every item (P0.3).
    @Test func unauthorizedDuringCapturePagingKeepsCheckpointAndResumesAfterAuthRecovery() async throws {
        let server = FakeDAVServer()
        let database = try AccountDatabase.temporary()
        defer { SyntheticLibrary.remove(database) }
        let library = LibraryStore(database: database)
        var files: [FakeDAVServer.File] = []
        for index in 0..<10 {
            let id = Int64(index + 1)
            let year = 1995 + index
            files.append(
                FakeDAVServer.File(
                    id: id, path: "/Photos/\(year)/photo-\(id).jpg", etag: "e\(id)", modified: unix(2026, 1, 2),
                    captured: unix(year, 6, 15)))
        }
        for file in files { server.put(file) }
        let engine = makeEngine(server, database: database, initialPageSize: 3, reconcilePageSize: 3)

        let captureRequests = Mutex(0)
        server.statusOverride.withLock {
            $0 = { request in
                guard request.kind == .indexByCapture else { return nil }
                let count = captureRequests.withLock {
                    $0 += 1; return $0
                }
                return count == 3 ? 401 : nil
            }
        }
        await engine.sync()

        #expect(try library.count() == 3, "only the page persisted before the 401 is stored")
        #expect(try database.syncValue(SyncEngine.Key.initialComplete) == nil)
        #expect(try database.syncValue(SyncEngine.Key.initialCaptureDone) == nil)
        let cursor = try #require(try database.syncValue(SyncEngine.Key.initialCursor))
        let interrupted = try SyncDiagnostics.read(from: database)
        #expect(interrupted.failedBatches == 1)
        #expect(interrupted.lastFailure == "HTTP 401 unauthorized")
        #expect(interrupted.retrieved == 3)
        #expect(interrupted.persisted == 3)
        #expect(interrupted.indexedItems == 3)
        #expect(interrupted.isBackfillActive)
        #expect(interrupted.backfillCursor == cursor)

        // Auth recovered: the next engine resumes below the persisted cursor, not from the newest item.
        server.statusOverride.withLock { $0 = nil }
        server.clearRequests()
        let resumed = makeEngine(server, database: database, initialPageSize: 3, reconcilePageSize: 3)
        await resumed.sync()

        let firstCapturePage = try #require(server.requests(.indexByCapture).first { !$0.body.contains("<d:gte>") })
        #expect(firstCapturePage.body.contains("<d:lt>"))
        #expect(try library.count() == files.count)
        #expect(try database.syncValue(SyncEngine.Key.initialComplete) == "1")
        let finished = try SyncDiagnostics.read(from: database)
        #expect(finished.initialComplete)
        #expect(finished.indexedItems == files.count)
    }

    /// Interruption during the reconcile walk after capture paging finished: the missing-capture items and the rest of
    /// the walk continue from the reconcile checkpoint. Capture paging is not started again and the index is not
    /// marked complete before the walk finishes.
    @Test func reconcileWalkInterruptionResumesWithoutRestartingCapturePaging() async throws {
        let server = FakeDAVServer()
        let database = try AccountDatabase.temporary()
        defer { SyntheticLibrary.remove(database) }
        let library = LibraryStore(database: database)
        var files: [FakeDAVServer.File] = []
        for index in 0..<15 {
            let id = Int64(index + 1)
            let year = 1980 + index * 3
            if index < 3 {
                // The oldest modification times: only on the last reconcile page, fetched by id.
                files.append(
                    FakeDAVServer.File(
                        id: id, path: "/Photos/\(year)/no-exif-\(id).png", etag: "e\(id)", modified: unix(1990 + index, 1, 1),
                        captured: nil, mime: "image/png"))
            } else {
                files.append(
                    FakeDAVServer.File(
                        id: id, path: "/Photos/\(year)/photo-\(id).jpg", etag: "e\(id)", modified: unix(year, 6, 15),
                        captured: unix(year, 6, 15)))
            }
        }
        for file in files { server.put(file) }
        let engine = makeEngine(server, database: database, initialPageSize: 100, reconcilePageSize: 3)

        // Let the first reconcile page through; fail the second page with 503 (maintenance).
        let reconcilePages = Mutex(0)
        server.statusOverride.withLock {
            $0 = { request in
                guard request.kind == .indexByModified, !request.body.contains("<d:gte>") else { return nil }
                let count = reconcilePages.withLock {
                    $0 += 1; return $0
                }
                return count >= 2 ? 503 : nil
            }
        }
        await engine.sync()

        #expect(try database.syncValue(SyncEngine.Key.initialCaptureDone) == "1")
        #expect(try database.syncValue(SyncEngine.Key.initialComplete) == nil, "partial walk must not count as complete")
        #expect(try database.syncValue(SyncEngine.Key.reconcileWalk) != nil)
        let reconcileCursor = try #require(try database.syncValue(SyncEngine.Key.reconcileCursor))
        #expect(reconcileCursor != "end")
        #expect(try library.count() == 12, "all captured items arrived; the 3 missing-capture items are still open")
        let interrupted = try SyncDiagnostics.read(from: database)
        #expect(interrupted.failedBatches == 1)
        #expect(interrupted.lastFailure == "maintenance mode")
        #expect(interrupted.initialCaptureDone)
        #expect(interrupted.isBackfillActive)
        #expect(interrupted.backfillCursor == reconcileCursor)
        #expect((interrupted.reconcileChecked ?? 0) > 0)

        // Restart: resume the reconcile walk only.
        server.statusOverride.withLock { $0 = nil }
        server.clearRequests()
        let resumed = makeEngine(server, database: database, initialPageSize: 100, reconcilePageSize: 3)
        await resumed.sync()

        #expect(server.requests(.indexByCapture).isEmpty, "capture paging is not repeated after the checkpoint")
        let firstReconcilePage = try #require(server.requests(.indexByModified).first { !$0.body.contains("<d:gte>") })
        #expect(firstReconcilePage.body.contains("<d:lt>"), "the walk continues from its stored cursor")
        #expect(try library.count() == files.count)
        #expect(Set(try library.gridItems(.all).map(\.fileId)) == Set(files.map(\.id)))
        #expect(try database.syncValue(SyncEngine.Key.initialComplete) == "1")
        #expect(try database.syncValue(SyncEngine.Key.reconcileWalk) == nil)
        #expect(try database.syncValue(SyncEngine.Key.reconcileCursor) == nil)
        let finished = try SyncDiagnostics.read(from: database)
        #expect(finished.initialComplete)
        #expect(finished.failedBatches == 1)
    }

    // MARK: Date parsing policy

    func parsedItem(
        captured: String? = nil, uploadTime: String? = nil, lastModified: String = "Wed, 21 Oct 2015 07:28:00 GMT"
    ) throws -> MediaItem {
        var props =
            "<oc:fileid>7</oc:fileid><d:getcontenttype>image/jpeg</d:getcontenttype><d:getetag>&quot;e7&quot;</d:getetag>"
            + "<d:getlastmodified>\(lastModified)</d:getlastmodified>"
        if let captured { props += "<nc:metadata-photos-original_date_time>\(captured)</nc:metadata-photos-original_date_time>" }
        if let uploadTime { props += "<nc:upload_time>\(uploadTime)</nc:upload_time>" }
        let xml = """
            <?xml version="1.0"?><d:multistatus xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns" xmlns:nc="http://nextcloud.org/ns">\
            <d:response><d:href>/remote.php/dav/files/alice/Photos/test.jpg</d:href><d:propstat><d:prop>\(props)</d:prop>\
            <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>
            """
        let resource = try #require(try MultiStatus.parse(Data(xml.utf8)).first)
        let connection = ServerConnection(
            serverURL: URL(string: "https://cloud.example.com")!, userId: "alice", loginName: "alice", appPassword: "secret",
            userAgent: "tests")
        return try #require(MediaParser.mediaItem(from: resource, connection: connection))
    }

    @Test func dateParsingKeepsValidHistoricalDatesAndFallsBackForInvalidMetadata() throws {
        let modified = Date(timeIntervalSince1970: unix(2015, 10, 21, 7, 28))

        // 1900 and the Unix epoch are valid historical capture dates and are preserved, not rewritten to mtime.
        let year1900 = try parsedItem(captured: "-2208988800")
        #expect(year1900.capturedAt == Date(timeIntervalSince1970: -2208988800))
        #expect(year1900.modifiedAt == modified)
        let epoch = try parsedItem(captured: "0")
        #expect(epoch.capturedAt == Date(timeIntervalSince1970: 0))

        // Invalid capture metadata is dropped; the item stays and its timeline timestamp falls back to modifiedAt.
        for invalid in ["NaN", "inf", "-inf", "1e30", "-1e30", "999999999999999"] {
            let item = try parsedItem(captured: invalid)
            #expect(item.capturedAt == nil, "\(invalid) is not a date")
            #expect(item.modifiedAt == modified)
            #expect(item.timestamp == modified)
        }

        // Upload dates: valid positive values are kept; invalid/non-positive ones are ignored.
        let uploaded = try parsedItem(captured: "NaN", uploadTime: "1800000000")
        #expect(uploaded.capturedAt == nil)
        #expect(uploaded.uploadedAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(try parsedItem(uploadTime: "not-a-number").uploadedAt == nil)
        #expect(try parsedItem(uploadTime: "-5").uploadedAt == nil)

        // Unparseable last-modified falls back to upload time, then capture time, then the epoch sentinel; the item
        // is never silently dropped.
        let fallbackUpload = try parsedItem(uploadTime: "1800000000", lastModified: "not a date")
        #expect(fallbackUpload.modifiedAt == Date(timeIntervalSince1970: 1_800_000_000))
        let fallbackCapture = try parsedItem(captured: "1000", lastModified: "not a date")
        #expect(fallbackCapture.modifiedAt == Date(timeIntervalSince1970: 1000))
        let allInvalid = try parsedItem(captured: "NaN", uploadTime: "NaN", lastModified: "not a date")
        #expect(allInvalid.modifiedAt == Date(timeIntervalSince1970: 0))
        #expect(allInvalid.timestamp == Date(timeIntervalSince1970: 0))
    }

    // MARK: Large historical dataset

    @Test func syntheticBenchmarkDatasetSpansMoreThanACenturyWithRecentSkew() {
        let items = SyntheticLibrary.items(0..<2000, of: 2000)
        let years = Set(items.map { utc.component(.year, from: $0.timestamp) })
        #expect(years.count >= 20, "the benchmark dataset covers many decades")
        #expect((years.min() ?? 2026) <= 1920, "the benchmark dataset reaches back past 1920")
        #expect(years.contains(2026))
        let currentYear = items.filter { utc.component(.year, from: $0.timestamp) == 2026 }.count
        #expect(Double(currentYear) / Double(items.count) < 0.25, "the current year must not dominate the dataset")
        #expect(Dictionary(grouping: items, by: \.fileId).filter { $0.value.count > 1 }.isEmpty)
    }
}

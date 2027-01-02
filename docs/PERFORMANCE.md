# Performance: how it is measured, baselines

SPEC §10 sets the budgets on devices (iPhone 15, M1 iPad Air, M1 MacBook Air, 100 000 photos). Until someone runs
DEVICE-TEST-PLAN D8 on hardware, these are the numbers we have: the store on synthetic 100 000-item and
200 000–1 000 000-item libraries (unit tests), and the app itself in the iPhone simulator and on the Mac against the
local test server (504 photos). Simulator
numbers are **indicative only**: it runs on the Mac's CPU and GPU, has no 120 Hz display and no memory limit like a
phone's. A regression of a baseline matters more than its distance to the budget.

## How

| What | Where | Tool |
|---|---|---|
| Store queries, search, map clustering, sync bookkeeping at 100 000 items | `LargeLibraryPerformanceTests` (unit tests, `PERF` lines) | Swift Testing, wall clock |
| Store at 200 000, 500 000 and 1 000 000 items (initial index, timeline, search, selection, map) | `ScaleBenchmarksTests` (`PERF` lines; JSON with `PHOTOS_PERF_JSON`) | Swift Testing, wall clock; Release build |
| Launch, scrolling, viewer paging, memory (iPhone, iPad) | `UITests/PerformanceTests` via `scripts/measure-performance.sh ios <udid>` | `XCTApplicationLaunchMetric`, `XCTOSSignpostMetric.scrollDecelerationMetric` / `scrollDraggingMetric` (hitch time ratio, frame rate), `XCTMemoryMetric`, `XCTClockMetric` |
| Launch → first pictures (every platform) | `LaunchMetrics` (PhotosMedia): log lines "Launch: first picture / first screen after N ms", time since the **process start** (kernel) | `log show`, collected by the script |
| Tile and viewer time to show | `CacheMetrics` (SPEC §18.1.3): Settings › Server › Cache performance, written to `Library/Caches/cache-metrics.json` | collected by the script |
| Mac scrolling | `PHOTOS_DEBUG_GRID_SCROLL` (Debug builds): the grid scrolls itself frame by frame with the window's display link; `FramePacing` records late frames | `scripts/measure-performance.sh mac <app>` |
| Mac memory | `footprint -p <pid>` (physical footprint, what the system's memory limits count) | the script |

The Mac is measured without XCUITest: XCUITest on macOS takes over the real pointer and keyboard. The script launches
the build in the background (`open -g`), never activates it, and stops only the process it started.

"First screen" is the 24th tile with a real picture — about the first screen of an iPhone at the default zoom; a Mac or
iPad window shows more tiles, so there it comes a little before the window is complete. The cached launch is what
SPEC §10 budgets ("cold launch → cached timeline visible"): the app was signed in and the previews were cached by a
previous run; the process is new.

## Baselines

Round 10, 2026-11-26, Mac with 18 cores (Apple silicon), Xcode 27, iOS 27.2 simulator, local test server
(Nextcloud 36 dev, 504 photos). **The Mac was heavily overloaded during these runs** (load average 600–840 on 18 cores:
six agents building and testing at once, three PHP test servers): every number below is several times what an idle
machine gives, and launch numbers most of all. They are a record of this run, not a verdict; repeat them on an idle Mac
before using them as a baseline (the round-4 store numbers on an idle Mac are in STATUS.md, §10 line).

### Store, 100 000 items (unit tests, Debug build, unoptimised)

| Budget (SPEC §10) | Measured | |
|---|---|---|
| Local search/filter < 100 ms | text search 0.2–45 ms (place, caption, file names, folder, two letters); place/month/tag filters 2–60 ms; a text that matches every row 952 ms | ✅ except the degenerate query |
| (filter as grid rows) | photos only 611 ms, whole timeline as grid rows 582 ms, as lightweight rows 184 ms | ⚠️ Debug and load; 58 ms in a Release build on an idle Mac (round 4) |
| Map: clustering < 200 ms per region change | cells world/Europe/city 4–19 ms, cells for MapKit 19–40 ms, a cluster's first page 13–70 ms, overview 51 ms | ✅ |
| Initial index of 100 000 items, complete < 10 min | 69 s for the store side (1000-row pages 602–620 ms) | ✅ store side; the network side needs a real 100 000-photo server |
| Incremental sync, no changes, < 500 ms | key scan 61 ms, favourite ids 0.5 ms, recent uploads due 21 ms (store side; one request per root by design, §5.4.4) | ✅ store side |
| Memories | on this day 7 ms; on this day + trips + year in review 503 ms (background) | ✅ |

### iPhone 17 Pro Max simulator (`PerformanceTests`, 5 iterations, load average 600–840)

| Budget (SPEC §10) | Measured | |
|---|---|---|
| Cold launch → cached timeline visible < 1.0 s | `XCTApplicationLaunchMetric` (first responsive frame) 41–96 s, mean 62 s; `LaunchMetrics` launch → first picture median 36.8 s (12–96 s, n=17), → first screen 38.5 s; XCUITest launch → first tile 19–61 s | ⚠️ not judgeable: `sample` shows the main thread in dyld loading (3 s of the first 8 s) and then in the **first** Core Animation commit (SwiftUI's first layout, toolbar bridging) for over 10 s — the whole Mac was 40× oversubscribed. Repeat on an idle Mac; D8 on a device |
| Scroll: no hitches at 120 Hz (< 1 ms/s) | the simulator reports only the signpost durations: deceleration of two fast flicks 2.43 s (±0.6 %), dragging 0.15 s; no hitch ratio, no frame rate | ⬜ needs a device (D8); the test is ready and reports hitches there |
| Fast scrolling shows BlurHash, then the preview | "Tile" signpost intervals while scrolling 0.1–0.2 ms (pictures from the memory/disk cache); time to show of the first screen's tiles in a new process p50 925 ms, p95 1 010 ms (n=40) | ✅ while scrolling; the launch figure is the load |
| Tap → viewer shows the 1024 preview, cached < 150 ms | cache metrics over 7 pages: first picture p95 0.01 ms (the tile's picture), 1024 preview p50 0.02 ms (prefetched neighbour), p95 125 ms; paging deceleration 0.33 s | ✅ |
| Memory while scrolling < 300 MB | scrolling: peak 99 MB, 83 MB after; viewer paging: peak 109 MB, 98 MB after; after launch 75–85 MB, but the **peak during launch** 77–383 MB (mean 196 MB, ±59 %) | ✅ scrolling and viewer; ⚠️ the launch peak varies a lot — look at it with Allocations on a device (D8) |

### iPhone 17 Pro Max simulator, second run (3 iterations, load average 20–110)

The same tests an hour later, when most other agents had finished:

| Budget | Measured | |
|---|---|---|
| Cold launch < 1.0 s | first responsive frame 9.5–14.0 s (mean 11.4 s); `LaunchMetrics` first picture median 9.5 s (7.2–30 s, n=13); XCUITest launch → first tile 11.5–16.8 s | ⚠️ **still ten times the budget with little load** — the most important open performance question. In the simulator the app is a 90 MB Debug dylib and the earlier `sample` showed the main thread in dyld and then for seconds in the first SwiftUI commit (`MediaGridScreen.body`, toolbar bridging, protocol-conformance lookups). Next step: Instruments › App Launch with a **Release** build on a device (D8); if it is still slow there, profile the first commit of the Library |
| Viewer 1024 preview, cached < 150 ms | p50 0.02 ms, p95 50 ms (n=5) | ✅ |
| Memory < 300 MB | after launch 72–74 MB, launch peak 73–99 MB; scrolling peak 95 MB; viewer peak 107 MB | ✅ (the 383 MB launch peak of the first run did not come back) |
| Scroll | deceleration 2.43 s, dragging 0.15 s (as before; no hitch numbers in the simulator) | ⬜ device |
| Tiles of the first screen in a new process | p50 676 ms, p95 733 ms (n=40) | ⚠️ part of the launch question |

### Mac (Debug build, `measure-performance.sh mac`, load average 150–450)

| Budget (SPEC §10) | Measured | |
|---|---|---|
| Cold launch → cached timeline visible < 1.0 s | `LaunchMetrics` launch → first picture median 2.2 s (1.9–3.7 s, n=7); sign-in + first sync 16 s to the first picture. The 24-tile "first screen" mark is not reached at launch (the restored window shows fewer tiles), only while scrolling (7.0 s) | ⚠️ over budget under this load; repeat idle (and in Release) |
| Scroll: no hitches | 16 s of debug scrolling at 4 000 pt/s: 28 fps, every frame late (766 ms/s) — **but the window was covered** (`windowVisible: 0`): macOS throttles the display link of a covered window, and the script may not bring it to the front | ⬜ not measurable this way; D8 on a Mac with the window in front, or the same script on a Mac nobody is using |
| Tap → viewer shows the 1024 preview (cached) < 150 ms | 51 ms (n=1, `PHOTOS_DEBUG_VIEWER=7`) | ✅ |
| Memory | 196–222 MB after launch (5 runs), 316 MB after scrolling the whole library twice | — (the 300 MB budget is the iPhone's) |

### Launch, round 10 phase 2 (what the time is spent on, and what was changed)

`LaunchMetrics` now also logs the steps on the way ("Launch: app code / app model / main view / library data after N
ms"), so a slow launch shows where the time went. Evidence from `xcrun xctrace record --template 'Time Profiler'`
(simulator: `--device <udid> --launch`; Mac: `--all-processes` while the build is opened in the background), `sample`
of all threads during the gaps, and those steps:

1. **Before `main` (simulator only).** 1.8–2.2 s of a 2.5–3.5 s simulator launch, Debug *and* Release builds: the main
   thread is in `dyld4::prepareSim` loading about 1 600 images (`DYLD_PRINT_LIBRARIES`; 78 linked directly, from
   SwiftUI, MapKit, AVKit, Vision and GroupActivities down) without a cached launch closure. On the Mac the app's code
   runs 115–130 ms after the process starts. Not something the app's code does; a device has prebuilt loaders for the
   OS's frameworks — measure it there (D8) before thinking about linking fewer frameworks.
2. **The Library's data came after the first frame.** The grid asked the store only from its `.task`, which runs after
   the window's whole first update *and* layout (`NSHostingView.layout`, toolbar layout: the main actor is not free
   before). So the first frame had no photos, and a second full update with the grid followed: 0.6–1.7 s later on the
   Mac under load, 0.1–9 s in the simulator under load (the store read itself takes 5 ms for 504 photos). Fixed:
   `LibraryLaunchPrefetch` reads the Library's first items (and the memories strip) off the main thread as soon as the
   root view is built, keeps them behind a lock (the main actor is busy), and the Library takes them in `onAppear`, so
   the grid and its cells are part of the first commit ("library data" now 0–90 ms after "main view").
3. **The memories strip arrived in its own update**, and in about half of the simulator launches the tiles' pictures
   then waited a second behind the strip's first layout. Fixed with the same prefetch.
4. **The diagnostics log was copied at launch**: `Diagnostics.persistLog` reads `OSLogStore`, a synchronous call to the
   log daemon that held a thread of the concurrency pool for about a second while the first screen loaded. The first
   copy now happens after 60 s (then every 5 minutes, as before).
5. **What is left on the main thread** (simulator, Debug): the first SwiftUI update and layout of the window (tab bar,
   toolbar, `MediaGridScreen`'s long modifier chain, the grid's cells) 0.5–1 s, of it about a third in Swift runtime
   type and protocol-conformance lookups that happen once per type (much less in Release); the grid header is measured
   again on every update of the Library (`PhotoGridController.updateGridHeaderHeight`, ~7 % of that update, in a file
   being split in phase 2 — left for later); BlurHash decoding of the first tiles on the main thread (~2 %).

Before/after, same method, alternating the two builds (base = `feat/r10-combined`), launches of a signed-in test build
with cached previews against 8089, Mac with 18 cores:

| | Base | With the fixes | Load average |
|---|---|---|---|
| iPhone 17 Pro Max simulator, Debug, launch → first picture (n=6 each) | 3.22–3.55 s, median 3.42 s | 2.64–3.35 s, median 3.06 s (pre-`main` 1.9–2.2 s of it) | 6–8 |
| iPhone simulator, Release (n=6 each, grid prefetch only) | 2.62–3.55 s, median 3.17 s | 2.48–3.49 s, median 3.0 s (pre-`main` 1.8–2.0 s) | 6–8 |
| Mac, Debug (n=8 each; the first launch of a build not counted) | 0.89–1.12 s, median 0.97 s | 0.88–1.20 s, median 0.93 s — within the noise ("main view" and "library data" both at 0.38 s) | 7–15 |
| Mac, Debug, under load | "main view" → "library data" 1.2–1.7 s | 0 ms | 100–150 |
| `PerformanceTests` with the fixes (iPhone simulator, 5 iterations) | (round-10 run at load 20–110: first responsive frame 9.5–14.0 s) | first responsive frame 5.3 s (±9 %), XCUITest launch → first tile 8.3 s; memory after launch 72 MB, scrolling peak 95 MB; all passed | 8–11 |

The first numbers of this round (9.5 s in the simulator, 2.2 s on the Mac) were taken at load 20–450; at low load the
base was already 3.4 s / 0.97 s. With the fixes the simulator spends two thirds of its launch before `main`, and the
rest is the first commit of the window. On an idle Mac the Library is complete about 0.9 s after the process started.

**Device measurement (D8).** Release build from Xcode on an iPhone 15 (or newer) with the 100 000-photo test account:
Instruments › App Launch, five cold launches after a reboot and five warm ones; Console.app filtered to subsystem
`com.nextcloud.photos`, category `performance` gives the same "Launch: …" steps per launch. Record pre-`main` (dyld),
"main view", "library data" and "first picture"; the budget is < 1.0 s to the cached timeline. If pre-`main` is above
~300 ms there, try weak-linking the frameworks only rare screens use; if the first commit dominates, profile it with the
SwiftUI instrument.

### Round 12 (speed, SPEC §22.4): tile cache, targeted sync, HEIC previews

2026-11-27, the same Mac (18 cores), load average 20–130 (five agents). Before/after in the same build where a switch
exists, alternating the two.

**Tile cache, per tile** (`TileCacheTests.measureLookups`, `PHOTOS_TILE_PERF=1`, Debug build, 100 000 synthetic
photos in 250 month files of 525 MB, 5 000 random photos, every month file opened on first use):

| | per tile |
|---|---|
| Disk cache: open the 256 px file, read, decode at 231 px (what a cell waits for today) | 0.608 ms |
| Tile cache: index lookup in the mapped month file, decode the 128 px tile | 0.177 ms |

A test library photo's tile is 9 KB (JPEG 0.7, 171×128); decoding one alone (-O build) 0.14 ms; wrapping raw pixels
would be 0.001 ms but cost 87 KB a tile on disk (SPEC §22.4.1).

**Tile cache, launch** (Mac, Debug, 8089, signed in, previews and tiles of the first screen cached; alternating
`PHOTOS_DEBUG_NO_TILES=1`, n=8 each; LaunchMetrics, ms since the process started):

| | With tiles | `PHOTOS_DEBUG_NO_TILES=1` |
|---|---|---|
| "first picture" (the first cell with a picture) | median 1499 ms (1225–2373) | median 1574 ms (1156–2595) |
| "first screen" (24 cells with pictures) | **median 1552 ms** (1273–2424) | median 1958 ms (1596–3416) |
| first picture → first screen | **median 50 ms** (40–90) | median 463 ms (294–821) |
| "library data" (the grid has its items) | 483–634 ms | 459–607 ms |

With the tiles the whole first screen comes with the first picture (the cells take their tiles while they are
configured); without them each cell shows its BlurHash and waits for the pipeline's disk read and decode. The first
picture itself is not earlier: the grid configures its cells about 0.7 s after it has its items (the window's first
layout, round 10's open question), on both sides. Load average 25–320 during these runs (other agents).

**Tile cache, launch, iPhone 17 Pro Max simulator** (iOS 27.2, Debug, 8089, the same alternation with
`SIMCTL_CHILD_PHOTOS_DEBUG_NO_TILES=1`, `simctl launch`, n=6 with tiles, n=5 without; load average 100–160):

| | With tiles | Without |
|---|---|---|
| "library data" | median 2488 ms (1748–3011) | median 2620 ms (1696–3356) |
| "first picture" | **median 2671 ms** (1882–3248) | median 4067 ms (3221–4308) |
| "first screen" | **median 2712 ms** (1915–3311) | median 4069 ms (3225–4311) |

Here the cells are configured soon after the grid has its items (about 180 ms), and with the tiles they have their
pictures then; without them the first pictures waited 1.4 s more for the pipeline under this load. (The UI tour
`TileCacheTourTests` takes a screenshot of each launch once the first cell exists; at that moment both already showed
pictures, so the screenshots do not show the difference, the log does.)

**Targeted sync** (`TargetedSyncIntegrationTests.measureWalks`, 20 160 photos in 261 folders, user `r12-speed` on
8093, Nextcloud 36 stock):

| | time |
|---|---|
| Launch, nothing changed (root PROPFIND, favourites SEARCH) | 0.43 s |
| Launch after one delete elsewhere, **targeted walk** (4 folders listed, 83 files; delta, by-id check, favourites) | **1.29 s** |
| The same delete with a **full walk** ("Sync now", 11 SEARCH pages of 2000) | 6.27–6.45 s |
| Initial sync and its first full walk (these synthetic files have no capture time: fetched by id) | 84–89 s |

The full walk grows with the library (about 0.3 s per 1000 photos here, so about 30 s for 100 000); the targeted walk
with the change (one listing per changed folder: the path from the root down). With the fake server, 40 rounds of
random changes (adds, deletes, moves, edits, renamed and removed folders, files outside the timeline) on 120 photos in 7
folders: 184–191 listings in all, the index equal to the server's after every round (`TargetedSyncTests`).

**HEIC instead of PNG for 1024/4096 px previews** (`PreviewCompactionTests.measureServerPreviews`, 12 PNG screenshots
uploaded to 8093, their server previews at 1024 and 4096 px; HEIC quality 0.7):

| | PNG (server) | HEIC | |
|---|---|---|---|
| Size, 24 previews | 35.3 MB | 3.2 MB | 9 % |
| Size, 1024 px | 69 KB – 859 KB | 14 KB – 152 KB | |
| Size, 4096 px | 249 KB – 4.9 MB | 43 KB – 545 KB | |
| Decode at 1024 px, 1024 px file | 2.9–8.8 ms | 8.3–11.9 ms | +3–8 ms |
| Decode at 1024 px, 4096 px file | 16.5–51.4 ms | 26.9–52.5 ms | ±, faster for the largest |
| Decode, all 24 | 403 ms | 551 ms | |

### Round 13 (speed, 2026-12-31): large libraries (200 000–1 000 000 items), bounded tile cache

Apple M4 Pro (12 cores), 24 GiB RAM, macOS 27.0 (26A428), Xcode 27.2, Release build, synthetic deterministic library
(`SyntheticLibrary`: 20 years, 8 % videos, 4 % Live Photos, 3 % favourites, 1 000-row pages), no network, no app UI.
One run of the suite per size: the initial index, the page costs and the database size are single measurements; most
queries are the best of three runs; the all-match search, memories and select-all are single runs. Two test files did not
compile optimised (`ImagePipelineTests` captured its `URLProtocol` in a `Task`; `MissingLoginTests` used a debug-only
`Keychain` helper) and were fixed in this pass, so `swift test -c release -Xswiftc -enable-testing` runs again.

| Metric | Target at 1M items | 200 000 | 500 000 | 1 000 000 | |
|---|---|---:|---:|---:|---|
| Initial index (store only, 1 000-row pages) | ≤ 40 / 100 / 200 s | 16.3 s | 43.6 s | 92.3 s | ✅ |
| Upsert of a 1 000-row page, last tenth | not grow with the index | 89.3 ms | 94.0 ms | 97.2 ms | ✅ (first tenth 73.4 / 76.7 / 79.2 ms) |
| Database bytes per asset (with search index) | ≤ 2 KiB | 687 B | 698 B | 701 B | ✅ |
| Timeline, lightweight rows (`timelineRows(.all)`) | ≤ 100 / 150 / 200 ms | 33.4 ms | 79.4 ms | 161.0 ms | ✅ |
| Timeline, full grid rows (`gridItems(.all)`, today's feed) | ≤ 100 / 150 / 200 ms | 141.1 ms | 333.6 ms | 760.2 ms | ❌ |
| Grid details of 200 tiles (`gridMedia`) | ≤ 30 / 40 / 50 ms | 0.2 ms | 0.2 ms | 0.2 ms | ✅ |
| Search: text 'berlin' (indexed) | ≤ 100 / 150 / 250 ms | 2.4 ms | 6.4 ms | 12.4 ms | ✅ |
| Search: one month (date range) | ≤ 50 / 75 / 100 ms | 0.6 ms | 1.3 ms | 2.5 ms | ✅ |
| Search: favourites | ≤ 100 / 150 / 250 ms | 15.0 ms | 38.9 ms | 73.5 ms | ✅ |
| Search: text 'photos' (matches every row) | ≤ 250 ms | 242.4 ms | 643.1 ms | 1 361.3 ms | ❌ worst case |
| Memories (on this day, trips, year in review) | no budget | 158.9 ms | 397.7 ms | 812.1 ms | |
| Select all: summary of the selection | no budget | 97.6 ms | 252.5 ms | 529.8 ms | |
| Map cells: Europe | ≤ 200 ms a region change | 18.3 ms | 59.4 ms | 121.5 ms | ✅ |

Scaling from 200 000 to 1 000 000 items (5× data): initial index 5.65×, full grid rows 5.39×, lightweight rows 4.83×,
search 'berlin' 5.10×, favourites 4.89×, bytes per asset +1.9 % — close to the 5× data growth (single runs per size, so
this shows scaling, not variance). The slight growth of the 1 000-row page (89.3 → 97.2 ms) is the initial index's small
superlinear part.

Chart: [store-scaling-2026-12-31.svg](media/store-scaling-2026-12-31.svg) (initial index, lightweight and full grid rows,
zoom summary before/after), rendered by `scripts/render-perf-chart.py` from the `PHOTOS_PERF_JSON` files and the summary
log.

Changes measured or made in this pass:

- **Tile cache month files stay bounded** (`TileCache`): at most 64 month files stay open (least recently used close and
  reopen on their next lookup); critical memory pressure closes them all (`PreviewCache`). Before, every month file
  opened while scrolling stayed mapped with its index dictionary until reset, so memory grew with the months browsed.
  Test: `TileCacheTests.openMonthFilesAreBounded` (74 months; ≤ 64 open; an evicted month opens again; `closeOpenMonths()`
  empties it; the critical memory-pressure handler in `PreviewCache` calls it but has no test of its own). RSS was not
  measured.
- **Zoom summary without a whole-library map** (`LibrarySummary`): the eager `places: [FileID: Int]` dictionary (one entry
  per photo) is gone. A zoom that starts from the grid finds the photo with the grid model's existing index (O(1),
  `GridModel.index(of:)`, given to the zoom model as `LibraryZoomModel.gridIndex`); `LibrarySummary.index(of:)` scans only
  as a fallback when there is no grid (tests). Build of 100 000 items (Release, best of 3): 41.2 → 34.7 ms (−16 %); the
  O(N) dictionary memory (a million entries at 1M items) is no longer allocated. RSS was not measured.
- **Prefetch trimming in one step** (`ImagePipeline.prefetch`): a batch is trimmed with one `removeFirst(excess)`, not
  one `removeFirst()` per key (quadratic before). Logic covered by `ImagePipelineTests`, no benchmark of its own.
- **Benchmarks at scale**: `ScaleBenchmarksTests` (synthetic 200k/500k/1M; `PERF` lines and JSON via `PHOTOS_PERF_JSON`).
- Store suite at 100 000 items re-run after the changes: unchanged within noise (initial index 7.96 s, full grid rows
  65.5 ms, lightweight rows 15.2 ms, one favourite 7.8 ms; baseline 7.99 s, 64.7 ms, 15.4 ms, 6.1 ms).

**NOT MEASURED** in this pass: app launch (cold/warm) and first pictures at scale; app memory (steady-state and peak) and
scroll FPS/120 Hz at 1M; endurance (30 min); network profiles (LAN/Wi-Fi/mobile/poor/offline); video, upload and image
pipeline benchmarks at scale. They need D8 on a device and the UI harness against a server.

Remaining bottlenecks at the end of Round 13 (with evidence) and what Round 14 below changed for each:

- The Library timeline used `observeGrid` and kept every `GridMedia` in memory, rebuilding the array and model on one
  change. **Round 14:** production uses `observeTimeline`/`TimelineRow` with incremental patches and a bounded detail LRU.
- Search matching every row returned the whole library (1.36 s and a 1M `GridMedia` array). **Round 14:** cursor-paged
  lightweight rows, bounded first page, progressive loading; the old unpaginated `search(_:)` remains for tests/legacy
  callers and is still slow by design (1.43 s at 1M on the new dataset).
- `LibrarySummary` and `LibraryLaunchPrefetch` kept full detailed items. **Round 14:** the summary has a lightweight
  file-id path with on-demand details (`SummaryDetailProvider`); launch prefetch builds `TimelineRow` + `GridModel`.
- Selection of very large sets still materializes `Set<FileID>` in the SwiftUI grid and items for actions; the store has
  predicate-summary and chunked-ID summaries, but the UI is not fully predicate-based (partial, see Round 14 limits).

### P0 historical distribution (2026-12-31): 200 000–1 000 000 items over ~125 years

Same host and Release configuration as Round 13 (Apple M4 Pro, 24 GiB, macOS 27.0, one run per size). `SyntheticLibrary` was
changed from 20 years to a realistic recent-skewed historical distribution: 45 % of events are in the last five years and the
rest go back to ~1901 (126 calendar years, 125.0-year span), with 7.5 % of visible items in 2026 instead of the whole dataset.
The scale test now asserts ≥ 100 years, > 100-year span, < 25 % current-year share and unique indexing, and prints the
`historical validation` line. This is a new measurement on the new dataset, **not** a before/after comparison with Round 13
(which used the old 20-year dataset; single runs, so small differences are not a speedup).

| Metric | Round 13 target (20-year data) | 200 000 | 500 000 | 1 000 000 | |
|---|---|---:|---:|---:|---|
| Initial index (store only, 1 000-row pages) | ≤ 40 / 100 / 200 s | 15.6 s | 41.5 s | 87.3 s | ✅ |
| Upsert of a 1 000-row page, first tenth | not grow with the index | 71.0 ms | 74.9 ms | 75.4 ms | ✅ |
| Upsert of a 1 000-row page, last tenth | not grow with the index | 80.8 ms | 84.8 ms | 90.7 ms | ✅ |
| Database bytes per asset (with search index) | ≤ 2 KiB | 686.8 B | 696.5 B | 691.9 B | ✅ |
| Timeline, lightweight rows (`timelineRows(.all)`) | ≤ 100 / 150 / 200 ms | 31.0 ms | 75.6 ms | 164.1 ms | ✅ |
| Timeline, full grid rows (`gridItems(.all)`, today's feed) | ≤ 100 / 150 / 200 ms | 126.8 ms | 331.3 ms | 695.0 ms | ❌ unchanged backlog |
| Grid details of 200 tiles (`gridMedia`) | ≤ 30 / 40 / 50 ms | 0.2 ms | 0.2 ms | 0.2 ms | ✅ |
| Search: text 'berlin' (indexed) | ≤ 100 / 150 / 250 ms | 2.4 ms | 6.1 ms | 13.0 ms | ✅ |
| Search: one month (date range) | ≤ 50 / 75 / 100 ms | 0.9 ms | 2.2 ms | 4.6 ms | ✅ |
| Search: favourites | ≤ 100 / 150 / 250 ms | 14.4 ms | 35.6 ms | 72.5 ms | ✅ |
| Search: text 'photos' (matches every row) | ≤ 250 ms | 222.1 ms | 635.8 ms | 1 434.9 ms | ❌ worst case |
| Memories (on this day, trips, year in review) | no budget | 176.3 ms | 434.9 ms | 869.2 ms | |
| Select all: summary of the selection | no budget | 92.3 ms | 242.2 ms | 487.8 ms | |
| Map cells: Europe | ≤ 200 ms a region change | 17.1 ms | 58.0 ms | 110.9 ms | ✅ |
| Historical check: years / span / items in 2026 | ≥ 100 years, < 25 % current year | 126 / 125.0 y / 7.5 % | 126 / 125.0 y / 7.5 % | 126 / 125.0 y / 7.5 % | ✅ |
| Eligible server items vs unique indexed items | must match | 198 974 = 198 974 | 497 477 = 497 477 | 995 012 = 995 012 | ✅ |

Eligible server items and unique locally indexed items are equal at all three sizes. The gap to 200 000 / 500 000 / 1 000 000
is by construction of the synthetic dataset, not a sync loss: the visible timeline and the unique-index assertion leave out
archived items and the hidden Live Photo video halves (`SyntheticLibrary`). Historical items were spread over 126 years in
the store. `ScaleBenchmarksTests.storeAtScale` asserts ≥100 years, a >100-year span, <25 % current-year share, unique visible
assets equal to the unique indexed rows, `years()` covering ≥100 years and summing to the visible count, and historical
results in text search/favourites plus non-empty map cells. The other queries in the table (timeline, month search,
memories, select-all, grid details) are timed without per-query historical assertions. `PhotosStoreTests/HistoricalMediaTests.swift`
asserts historical inclusion across timeline sections, years, month/day boundaries, search, favourites, albums, memories,
map, and original-URL/preview availability with 1900–2026 fixtures, and covers capture/reconcile interruption (offline and
HTTP 401) resume, including an engine restart. Those use a stubbed server, not a real Nextcloud library, and do not load
real thumbnails or render UI.

**NOT MEASURED / NOT VERIFIED in this pass:** real server sync of 200k/500k/1M historical items; thumbnails and original
media for historical assets on a real server/device; app launch, grid rendering, memory and scrolling at scale with the
historical dataset; device background/restart persistence; real Nextcloud (including Authentik SSO) authentication timings.
This is the baseline on the broader historical dataset; the Round 14 measurements and changes follow below.

### Round 14 (speed and reliability, 2026-12-31): production lightweight timeline, paged search, incremental updates

Host and configuration: Apple M4 Pro (12 cores), 24 GiB RAM, macOS 27.0, Xcode 27.2, Release build
(`swift test -c release -Xswiftc -enable-testing`), deterministic `SyntheticLibrary` (about 125 historical years,
recent-skewed 45 % in the last five years, JPEG/HEIC/PNG/RAW, 8 % videos, 4 % Live Photos, screenshots, Unicode file
names, 2 % missing metadata, varied aspect ratios, 3 % favourites, 50 % geotagged, 8 albums, 4 tags, deterministic
fixed-width search markers; only marked rows have `isArchived` cleared so search targets have exact counts, while all
other synthetic archived rows stay archived). One process per size; 5 runs per query (3 for batches ≥ 1 000; 1 for the
initial index and complete traversals). JSON records minimum, median, maximum, population standard deviation and
nearest-rank p95/p99 for every metric (`/tmp/r14-v2-{200k,500k,1m}.json` in this session, reproducible with the
workflow and command below). **The dataset differs from Round 13** (125 years and collections instead of 20 years and
no collections), so the Round 13 columns are context, not a controlled A/B speedup; the new database is larger per asset
(763–791 B against 687–701 B) because of the collection rows.

Round 13 against Round 14 at one million indexed assets (medians):

| Metric at 1 000 000 assets | Round 13 (20-year data) | Round 14 (125-year data) | Target | Status |
|---|---:|---:|---:|---|
| Initial local store indexing | 92.3 s | 90.55 s | ≤ 200 s | ✅ |
| Upsert of a 1 000-row page, last tenth | 97.2 ms | 115.39 ms | not grow with index | 🟡 slower; see below |
| Database bytes per asset | 701 B | 763.48 B | ≤ 2 KiB | ✅ |
| Lightweight timeline (`timelineRows(.all)`) | 161.0 ms | 167.76 ms | ≤ 200 ms | ✅ |
| Full grid rows (`gridItems(.all)`, legacy API) | 760.2 ms | 710.01 ms | not used by production | legacy comparison only |
| Grid details of 200 tiles (`gridMedia`) | 0.2 ms | 0.21 ms | ≤ 50 ms | ✅ |
| Search: `berlin` (indexed text) | 12.4 ms | 13.50 ms | narrow ≤ 100 ms | ✅ |
| Search: one month (date range) | 2.5 ms | 4.81 ms | narrow ≤ 100 ms | ✅ |
| Search: favourites | 73.5 ms | 72.42 ms | narrow ≤ 100 ms | ✅ |
| Search: `photos` (old unpaginated API) | 1 361.3 ms | 1 368.83 ms | replaced in production | ⬜ legacy API only |
| Search first page, 1 match | not measured | 30.97 ms | ≤ 250 ms | ✅ |
| Search first page, 100 matches | not measured | 30.07 ms | ≤ 250 ms | ✅ |
| Search first page, 1 000 matches | not measured | 1.06 ms | ≤ 250 ms | ✅ |
| Search first page, 10 000 matches | not measured | 1.22 ms | ≤ 250 ms | ✅ |
| Search first page, 100 000 matches | not measured | 1.40 ms | ≤ 250 ms | ✅ |
| Search first page, all 1 000 000 rows | not measured | 1.52 ms | ≤ 250 ms | ✅ |
| Search count, all rows | not measured | 375.98 ms | practical | async, not first page |
| Memories (on this day, trips, year in review) | 812.1 ms | 845.87 ms | no budget | 🟡 O(N), slightly slower on new data |
| Select-all summary by IDs (chunked JSON) | 529.8 ms | 608.41 ms | no materialization | partial; see limits |
| Select-all summary by predicate (store API) | not available | 305.92 ms | no materialization | ✅ store; UI partial |
| Map cells: Europe | 121.5 ms | 112.18 ms | ≤ 200 ms | ✅ |
| Process max RSS at end (benchmark harness) | not measured | 1.29 GiB | not a device budget | see memory note |

First page against complete traversal (median, milliseconds; complete traversal is a single run and only checks that every
match is reachable through the cursor):

| Query | Assets matched | First page 200k / 500k / 1M | Complete traversal 200k / 500k / 1M | Count 200k / 500k / 1M |
|---|---:|---:|---:|---:|
| `r14m000001` | 1 | 30.60 / 31.60 / 30.97 | 30.91 / 31.50 / 30.26 | 0.36 / 0.36 / 0.39 |
| `r14m000100` | 100 | 30.11 / 31.40 / 30.07 | 29.65 / 31.25 / 30.26 | 0.41 / 0.38 / 0.40 |
| `r14m001000` | 1 000 | 1.05 / 1.06 / 1.06 | 27.28 / 28.54 / 28.30 | 0.59 / 0.59 / 0.61 |
| `r14m010000` | 10 000 | 1.20 / 1.25 / 1.22 | 75.45 / 78.46 / 77.54 | 4.54 / 4.41 / 4.61 |
| `r14m100000` | 100 000 | 1.43 / 1.43 / 1.40 | 725.30 / 734.69 / 739.27 | 48.68 / 48.39 / 49.26 |
| `photos` | all rows | 1.55 / 1.52 / 1.52 | 1 662.94 / 6 923.15 / 23 217.24 | 73.22 / 184.91 / 375.98 |

Complete traversal of all rows takes 23.22 s at 1M because each 1 000-row page fetches details for 1 000 rows and
1 000 pages run sequentially; the first page is 1.52 ms and all results stay accessible. Narrow queries with fewer than
201 newest matches fall back to the FTS path (about 30–32 ms); broad queries stop after 201 matches in the newest prefix
scan.

All sizes (medians; full min/max/sd/p95/p99 in the JSON files):

| Metric | 200 000 | 500 000 | 1 000 000 |
|---|---:|---:|---:|
| Initial index (store only) | 15.90 s | 42.06 s | 90.55 s |
| Upsert 1 000-row page, first tenth | 72.02 ms | 74.75 ms | 77.90 ms |
| Upsert 1 000-row page, last tenth | 80.70 ms | 101.56 ms | 115.39 ms |
| Seed 8 albums and 4 tags | 3.14 s | 7.70 s | 17.09 s |
| Database bytes per asset | 791.00 B | 774.50 B | 763.48 B |
| Grid details of 200 tiles | 0.21 ms | 0.21 ms | 0.21 ms |
| Lightweight timeline rows (5-run median, sd) | 31.85 ms (0.75) | 79.48 ms (4.13) | 167.76 ms (5.40) |
| Full grid rows (legacy API, 5-run median) | 129.78 ms | 335.97 ms | 710.01 ms |
| Favourite change x1 / x10 / x100 / x1 000 / x10 000 | 1.66 / 1.59 / 1.64 / 1.77 / 3.12 ms | 4.11 / 4.06 / 4.03 / 4.25 / 5.93 ms | 8.78 / 8.71 / 8.76 / 8.91 / 11.38 ms |
| Insert + remove one item | 32.80 ms | 77.92 ms | 161.94 ms |
| Search first page, all rows | 1.55 ms | 1.52 ms | 1.52 ms |
| Search count, all rows (3-run median) | 73.22 ms | 184.91 ms | 375.98 ms |
| Memories | 176.05 ms | 418.50 ms | 845.87 ms |
| Select-all summary by IDs / by predicate | 119.75 / 58.67 ms | 300.73 / 149.11 ms | 608.41 / 305.92 ms |
| Map cells: Europe | 17.55 ms | 53.62 ms | 112.18 ms |
| Process max RSS after indexing | 111.7 MiB | 172.9 MiB | 251.9 MiB |
| Process max RSS at end of benchmark | 350.6 MiB | 730.3 MiB | 1.29 GiB |

All assertions in `ScaleBenchmarksTests` passed for all three sizes, including exact counts for the six marker queries,
199 504 / 498 007 / 995 542 visible eligible items equal to unique indexed rows (the rest are archived or hidden Live Photo
video halves), 126 years over a 125.0-year span,
7.5 % in 2026, and optimised-only first-page targets. Tests run at 200k and 500k use the same built binary, so the
whole benchmark is deterministic; variance is shown in JSON and is not hidden by best-of-three.

What changed in production (not only in the store):

- **Timeline:** `GridFeed.observeTimeline` drives `TimelineScreen`; `GridModel` stores lightweight `TimelineRow` rows
  with stable ids, sections and stack metadata; `detailCache` is a bounded LRU loaded in batches with `gridMedia(ids:)`
  or `gridMediaForSearch(ids:)`. The device-layer merged path uses the legacy feed only when device photos are shown.
  `LibraryLaunchPrefetch` reads lightweight rows; `LibrarySummary` has a file-id path with `SummaryDetailProvider` for
  key/highlight details; zoom, stacking, show-in-timeline, selection and prefetch read `TimelineRow` or details on demand.
  A `.structure` reload clears cached tile details. Stack plans are refreshed when rows are added, moved or removed, so
  a new copy joins its stack and leaders do not keep stale members; ordinary favourite/content changes stay on the
  incremental path without recomputing stacks.
- **Incremental changes:** `observeTimelineUpdates` emits `.replace` or `.patch` (inserted/changed/removed rows);
  `GridModel.applyingPatch` updates only affected rows/sections and preserves unrelated tiles and sections. The
  production change observer keeps batches up to 20 000 rows incremental (a test covers 10 000 favourites arriving as
  one patch); tests cover favourite, date metadata changes, insert, remove and a new stack copy; the benchmark measures
  batches of 1, 10, 100, 1 000 and 10 000 favourite changes plus insert+remove. A single change does not rebuild the
  model or timeline.
- **Search:** `searchPage` uses cursor pagination over lightweight rows; the first page scans the 5 000 newest rows of
  the timeline index joined with `searchIndex.text`, returns early when it already has enough matches, and falls back
  to the full FTS query otherwise (so results are never truncated). `searchCount` is asynchronous; collection-only
  album items are merged in via `albumOnlyMatches`; `SearchScreen`/the store load more on scroll and cancel obsolete
  work; `loadMore` applies each page to the existing model with a patch instead of rebuilding all accumulated rows and
  sections; a bounded detail cache holds `GridMedia` for visible results.
- **Memories:** the trip query streams the timeline index in order and clusters on the fly; unqualified runs are
  dropped without materializing them. It avoids a whole-library sort and temporary window table (a SQL window version
  was 1.29 s at 500k and was replaced). On this dataset most items fall in qualifying runs, so the result is close to
  Round 13 (O(N)); it is not a claimed speedup.
- **Select all:** `selectionSummary(matching:)` counts permissions/favorites from one SQL predicate without loading
  IDs or items; the ID path uses JSON chunks of 20 000 through `json_each` and one primary-key query per chunk instead
  of thousands of bound literals. The SwiftUI grid still tracks selection as `Set<FileID>` and materializes items for
  bulk actions, so the predicate path is verified at store level only and is not yet the production selection model.
- **Video and memory pressure:** `VideoStreaming` uses the disk-backed `HTTPClient.download` path for range chunks and
  for servers that ignore `Range`, keeping whole bodies in a temporary file and streaming disk reads in bounded chunks
  (including reads to the end of the file) with cleanup instead of loading a whole video into memory. `PreviewCache.handleMemoryPressure(critical:)`
  is shared by the notification handler and tested directly (the OS notification delivery itself is not injected).
  `TileCache` keeps at most 64 month files open.
- **Startup and launch metrics:** `LaunchMetrics` records `first timeline` (when the timeline appears) and
  `background sync` (when sync starts); app memory, cold/warm device startup budgets, first thumbnail and first
  interactive frame still need a device run.

Honest scope of the numbers and what is not verified:

- These are **synthetic database benchmarks**, not real media processing, network or UI benchmarks. No thumbnails are
  decoded, no SwiftUI/UIKit/AppKit views render, no server is contacted and no real video plays.
- **Memory:** the benchmark process keeps the legacy full `GridMedia` array (`gridItems(.all)`, one million objects)
  alive for comparison, so its max RSS at end (1.29 GiB at 1M) is a harness high-water mark, not app memory and not the
  lightweight timeline footprint. `TimelineRow` holds no strings and is much smaller than `GridMedia`; it does carry
  stack metadata (`stack: [FileID]`, empty for ordinary tiles), and its exact footprint was not measured. Production RSS,
  Swift heap allocations, decoded image buffers, FDs, startup/scroll/search/zoom/viewer/background-sync memory and leaks
  were not measured with Instruments or on a device. Bounded caches (`detailCache`, tile cache months, preview cache
  budgets) are verified by tests, not by a device memory trace.
- **Startup/frame rate:** no cold/warm startup timings, FPS, frame-time percentiles, dropped frames, hitches or
  main-thread stalls were measured; no 120 Hz or 60 Hz claim is made.
- **Endurance:**   `UITests/EnduranceTests.swift` is a 30-minute harness (scroll with rapid reversals, zoom levels,
  viewer open/close, play attempt and favourite toggle attempt, search, albums, pull-to-refresh) with XCTest
  clock/memory/CPU metrics and cycle logs. It was **not built or run** (needs a signed iOS app, simulator/device and
  real server login). It does not yet instrument network request counts/failures, cache-eviction counts or controlled
  authentication-recovery steps.
- **Network/real sync:** no LAN/Wi-Fi/mobile/offline profile, request-count, video startup/seeking latency or real
  200k–1M server sync benchmark. Video streaming disk-path and large upload chunking are covered by unit tests with a
  stubbed server only.
- **Auth and historical media:** code-level fixes and stubbed-server tests exist (Round 14 P0 sections in
  `STATUS.md`); the real ~2-minute logout, real Nextcloud/Authentik login, Keychain after device restart and real
  historical thumbnails/rendering remain unconfirmed without infrastructure.

## Timeline detail cache follow-up (2027-01-02)

- Full lightweight timeline updates now retain their day/month/year sections, matching the launch model and the
  detailed device timeline. Pure zoom/resection and skeleton changes keep the existing detail cache.
- New tile details are admitted in batches; new IDs append directly to the LRU, and the extra entries are evicted
  with one prefix removal. Reloading a large section examines only resident detail keys, not every photo in the
  section. Invalidation removes affected entries in one LRU pass.
- A release-mode **algorithm-only** microbenchmark (`scripts/benchmark-grid-detail-cache.swift`, Apple M4 Pro,
  Xcode 27.2, 100,000 distinct new IDs in 200-ID batches, 2,048-entry capacity) compared the previous insertion
  loop with the new batched loop. One warm-up, six alternating-order measured iterations, identical final cache
  contents and LRU order. Median: 107.8 ms → 10.6 ms (10.2× faster); original range 98.6–209.8 ms, new range
  9.6–12.2 ms. Other build/test work was active on the Mac; the timing is indicative and deliberately not a UI
  frame-rate, real image-decoding or whole-app performance claim. The regression tests verify bounded eviction
  and preservation of detailed rows across a layout change.

```sh
swiftc -O scripts/benchmark-grid-detail-cache.swift -o /tmp/photos-detail-cache-benchmark
/tmp/photos-detail-cache-benchmark
```

## Re-running

```sh
cd Packages/PhotosKit
PHOTOS_PERFORMANCE_ITEMS=1000000 PHOTOS_PERF_JSON=/tmp/scale-1m.json \
  swift test -c release -Xswiftc -enable-testing --filter ScaleBenchmarksTests
swift test -c release -Xswiftc -enable-testing --filter "LargeLibraryPerformanceTests|StoreHotPathPerformanceTests"
cd ../..
xcodegen generate
scripts/measure-performance.sh ios <simulator udid> /tmp/perf-ios      # about 20 minutes on an idle Mac
xcodebuild -scheme NextcloudPhotos -destination 'platform=macOS' CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM= PHOTOS_BUNDLE_ID=com.example.photos.perf -derivedDataPath /tmp/dd-perf build
scripts/measure-performance.sh mac "/tmp/dd-perf/Build/Products/Debug/Nextcloud Photos.app" /tmp/perf-mac
```

Xcode's own performance baselines (`xcbaselines`) live in the generated project, which is not committed; compare with
the tables here instead, and update them in the same change when a number moves for a known reason.

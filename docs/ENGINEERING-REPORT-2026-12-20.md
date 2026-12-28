# Engineering report — Nextcloud Photos for Apple (2026-12-20)

A self-contained HTML version with diagrams is in [engineering-report-2026-12-20.html](engineering-report-2026-12-20.html).

## 1. Executive summary

The repository is already a mature, heavily tested multiplatform Swift application (564 source files, 239 test
files, nine app/extension targets across six Apple platforms, 1,600+ unit tests/checks in the package). It is not a
thin WebDAV browser. This pass audited the code, ran the test suites and fixed four confirmed bugs with regression
tests (a fifth, BUG-5, was fixed in a later pass):

1. **Face covers were mis-cropped on non-square photos** (`fix(people)`). The displayed crop ignored the photo's
   aspect ratio and pushed off-centre faces out of their tile (up to ~60 % of the tile width on a 4:3 photo).
2. **The preview compactor had a scan/idle race** (`fix(images)`). A test failed in the full suite with an earlier
   preview still stored as PNG; the scan task and `waitUntilIdle()` were not synchronized.
3. **Redirects could carry Basic auth to another server** (`fix(networking)`). `SessionDelegate` did not implement
   redirect handling, so URLSession's defaults applied to pre-emptive `Authorization` headers. Redirects to another
   host, port, subdomain or `https → http` downgrade now lose the header.
4. **Google Takeout ZIP import treated macOS metadata as photos** (`fix(import)`). `__MACOSX/…/._IMG_0001.jpg`
   resource-fork files passed the `.jpg` filter and became import items, which would have been uploaded. This made
   the Takeout ZIP tests fail on macOS (15 test issues, 2 suites).

Validation in this session: package build with tests (`swift build --build-tests`) passes; the macOS app target
builds with `xcodebuild` (**BUILD SUCCEEDED**); eight test targets pass except for an intermittent, environment-level
AVFoundation stall in `PhotosMediaTests` (see §22). No live Nextcloud server, simulator, device or UI run was
available in this session, so integration, UI and accessibility behaviour were reviewed from code and existing tests
only, not re-executed.

A final independent audit of the branch found three follow-up gaps; all are fixed in commits `6d187aa`, `d720d7f`
and `97b7a2e` (see §7): the `X-Recognize-Api-Key` header was not stripped off-server, background uploads did not
use the redirect rule, and face covers did not reload after an edit changed the rendition.

A further pass fixed `NetworkError.from(status:)`, which accepted all 3xx as success while `HTTPResponse.isSuccess`
accepts only 2xx (`80f275b`, BUG-5), inspected the upstream GitHub issues and pull requests (§28), and ran the
existing synthetic 100 000-item performance tests in an unoptimised Debug build (§12): initial index 17.86 s,
100 000 lightweight timeline rows 86 ms, tile-cache lookup 0.109 ms.

A final frontend pass implemented the two open frontend issues from the repository in `d73fc32`: the compact Library
view picker of issue #46 (short-label glass capsule on iPhone, iPad and Vision Pro; VoiceOver keeps "All Photos") and
the "My Photos" / "All Photos" switch of issue #47 (a Library scope menu, shown while partner folders are in the
timeline, over the account's existing partner setting). Unit tests were added; the macOS app and the generic iOS and
visionOS app targets build. **No UI was viewed** (no simulator, device or live server in this session), so the visual
result remains unverified.

A second frontend pass on 2026-12-21 (`ad455f5`, `4cc8474`, `870c47c`, `36893e3`, `273fb4d`) brought the iPhone app
closer to Apple Photos: a rich Search tab start screen (recent searches, quick filters, people portraits, album covers,
wrapping chips for places, categories, tags, cameras and lenses), the iPhone editor's truncated title removed and
filter thumbnails in the Filters tool, album/smart album/Favorites cards with captions below the cover, SF Pro instead
of rounded numerals, and Utilities in one grouped card. `PhotosAppUITests` (344 tests / 62 suites), lint and the macOS,
generic iOS and generic visionOS builds pass. **No UI was viewed**, so the visual result remains unverified.

A native pass on 2026-12-21 (working tree, uncommitted) makes the Library behave like Apple Photos: queries still return
newest first, but `GridModel` shows items oldest first with the newest at the bottom, opens at the bottom, stays there
when new photos arrive and keeps the photo at the top across zoom, resize and rotation; the skeleton's placeholders sit
before the loaded items (older months first). It also replaces the animated wash/hero gradients, the generated photo wall
and the login glass card with the system's grouped background and native controls, bounds the waits of the AVFoundation
video writers (fixing the intermittent `PhotosMediaTests` film hang: the full package run passed 1,905 tests in 365
suites in 26 s), and merges upstream PR #48 (GRDB 7.12.1) into the branch (`a0f1961`). See §29.

## 2. Starting commit

- Branch `main`, commit `18437e53fbfb44288818c6122a5b073db3b682b5`
  (`docs(readme): a product page that shows why the app is worth it — screenshots, animations, widgets (#45)`).
- Local work branch: `fix/audit-r13`.
- No remote fetch or push was performed; the repository's 48 local remote-tracking branches and recent history were
  inspected locally.

## 3. Final commits

| Commit | Subject |
|---|---|
| `89a3623` | fix(people): crop face covers with the photo's aspect ratio |
| `65bce53` | fix(images): track the compactor's cache scan so waiting for idle is safe |
| `0627763` | fix(networking): keep the login on the same server across redirects |
| `b97dbb8` | fix(import): skip macOS metadata files in Takeout ZIP archives |
| `6d187aa` | fix(networking): also strip the Recognize key and guard background uploads |
| `d720d7f` | fix(people): reload face covers when the photo's edit changes |
| `97b7a2e` | test: cover oversized face boxes, ZIP system metadata, and drop a sleep |
| `26fd012`, `b4361f8` | docs: engineering report 2026-12-20 (first version and audit update) |
| `80f275b` | fix(networking): treat unfollowed redirects as errors |
| `d73fc32` | feat(library): compact view picker and My/All Photos switch |
| docs commit after `d73fc32` | docs: frontend pass in SPEC, STATUS and the report |
| `ad455f5` | feat(search): Apple Photos-style start screen with people, albums and categories |
| `4cc8474` | feat(editor): filter thumbnails and no truncated title on iPhone |
| `870c47c` | feat(albums): captions below covers, system numerals, grouped utilities |
| `36893e3` | style(ui): system numerals across the app, search landing polish |
| `273fb4d` | polish(search): selection haptic when a search filter changes |
| docs commit after `273fb4d` | docs: iPhone frontend pass in SPEC, STATUS and the report |
| `a0f1961` | Merge remote-tracking branch 'origin/main' into fix/audit-r13 (upstream PR #48, GRDB 7.12.1, `9d75c9c`) |
| working tree (uncommitted) | native pass 2026-12-21: bottom-anchored grid, system surfaces, faster lookups, bounded video writer, crash/login fixes, docs (§29) |

All commits are on the local branch `fix/audit-r13`; nothing was pushed.

## 4. Existing architecture

- **Targets:** `NextcloudPhotos` (iOS, iPadOS, macOS, visionOS), `ShareExtension`, `NotificationService`, `Widgets`
  (iOS, macOS, visionOS), `BackgroundUpload` (ExtensionKit, PhotoKit background upload), `NextcloudPhotosTV` +
  `TopShelf`, `NextcloudPhotosWatch` + `WatchWidgets`, and two UI-test bundles. Configuration is generated by
  XcodeGen from `project.yml` (Xcode 27.2, Swift 6, deployment targets iOS/macOS/visionOS/tvOS/watchOS 27).
- **Modules (`Packages/PhotosKit`):** `PhotosModel` (value types), `PhotosDomain` (pure algorithms),
  `PhotosNetworking` (`HTTPClient`, DAV/OCS, Login Flow v2, feature detection, Photos/Recognize APIs, uploader),
  `PhotosStore` (GRDB database per account, queries, `SyncEngine`, `Outbox`), `PhotosMedia` (preview cache, image
  pipeline, editing, FaceAnalysis, film export), `PhotosBackup` (PhotoKit backup, ledger, matcher, imports),
  `PhotosCore` (`AppModel`, `SessionModel`, keychain, accounts, extensions), `PhotosAppUI` (SwiftUI + UIKit/AppKit
  grid, viewer, editor, screens).
- **Only third-party dependency:** GRDB.swift (SQLite), MIT. Project licence MIT, REUSE headers.
- **CI:** `.github/workflows` — lint, REUSE, unit tests on macOS and iOS simulator, Debug builds (iOS, macOS,
  visionOS), unsigned Release archives, nightly performance and integration tests.
- **Feature detection:** capability-based; optional server apps (Recognize, Contacts, notify_push, Tags, Trash,
  Talk) are detected and hidden when absent.

Docs reviewed: `README.md`, `CONTRIBUTING.md`, `docs/ARCHITECTURE.md`, `docs/STATUS.md` (2,105 lines),
`docs/SPEC.md` (relevant sections), `docs/reference/*` (web/server API notes), `project.yml`, `Package.swift`.

## 5. Confirmed bugs

| ID | Priority | Bug | Evidence | Status |
|---|---|---|---|---|
| BUG-1 | P1 | Face covers ignore photo aspect ratio and misplace faces on landscape/portrait photos | Code: `FaceCroppedPreview` mapped box fractions to a square frame independent of image size; math shows 60 % tile-width error for x=0.75 on 4:3 | Fixed in `89a3623`, edit refresh `d720d7f`, 8 new tests |
| BUG-2 | P1 (test flake) | Preview compactor scan not synchronized with idle wait; `PreviewCompactionTests` failed in full run | Full-suite log: `cacheQueuesWhatItStoresAndTheScanFindsTheRest` line 109 `type(earlier) → "public.png"` | Fixed in `65bce53` (sleep removed `97b7a2e`), suite passes |
| BUG-3 | P0 (security) | Redirects may forward pre-emptive Basic auth (and the Recognize API key) to another host/port or over http downgrade; background uploads had no redirect rule | `SessionDelegate` implemented no redirect delegate; `ServerConnection.standardHeaders` always carries `Authorization` and `AccountServices` adds `X-Recognize-Api-Key`; `BackgroundSessionDelegate` lacked the callback | Fixed in `0627763`, `6d187aa`, 9 new tests |
| BUG-4 | P1 (data integrity) | Takeout ZIP import adds macOS `__MACOSX/._*` metadata and hidden files as photos | `PhotosBackupTests` failed on macOS: `TakeoutPlanTests` 2 issues, `TakeoutImporterTests` 10 issues (zip vs folder plans differed; upload list/count wrong) | Fixed in `b97dbb8`, unit test `97b7a2e`, suite passes (238 tests) |
| BUG-5 | P2 (correctness) | Unfollowed 3xx responses counted as success in `NetworkError.from(status:)`; callers parsed empty redirect bodies | Code: `HTTPTypes.swift` returned nil for `200..<400` while `HTTPResponse.isSuccess` is `200..<300`; no 304 use in code | Fixed in `80f275b`, 3 new tests |

### Observed but not a reproducible app bug

- **Intermittent hang of `PhotosMediaTests`** in video/film tests (`FilmExporterTests`,
  `FilmLookFilterTests`). Between 3 and 6 of 8 runs timed out at 45–180 s with 0 % CPU and all threads idle
  (`sample`: CoreMedia `videocompression`/`formatwriter` semaphores waiting, no Swift frames). The same suite
  completed twice with **269 tests in 54 suites passed in ~7.5 s**, and every film test passes individually
  (`thenAndNow` video writer also passes). This looks like an AVFoundation/CoreMedia stall on this machine (Xcode
  27.2 / macOS 27.0, hardware encoder), not deterministic app logic. Not fixed; documented in §24.
- **Takeout import failures** were present at the starting commit and are fixed by BUG-4.

## 6. Root causes

- **BUG-1:** `FaceCroppedPreview` used `side = max(box.width, box.height) * 1.4`, `scale = 1/side` and offsets on
  `proxy.size` while `PreviewImage` aspect-filled the photo into a square frame. Face boxes are fractions of image
  width and height (top-left origin); a square pixel crop needs the image aspect ratio. The crop also did not clamp
  at image borders.
- **BUG-2:** `scanOnce` set `scanned = true` and returned; its detached task enumerated files later. `waitUntilIdle`
  only observed `running || !pending.isEmpty`, so it could return inside that window. In production the enqueue still
  happened; the defect was the unsynchronized state (and a race in the test).
- **BUG-3:** `SessionDelegate` only handled authentication challenges. URLSession follows redirects by default;
  pre-emptive Basic auth in `URLRequest` is not safely stripped by policy code of the app. Requests also include
  `OCS-APIRequest` and the user agent; the app password is the sensitive part.
- **BUG-4:** `ExportFiles.open` added all non-directory entries of every ZIP. macOS's `ditto` archive stores
  AppleDouble copies under `__MACOSX/…/._<name>`; `._IMG_0001.jpg` has a `.jpg` extension, so `ExportFiles.kind`
  classified it as an image. Folder imports used `.skipsHiddenFiles` and did not see them, so ZIP and folder plans
  (and the resume key) diverged.

## 7. Implemented fixes

1. **`89a3623` — Face covers.** New pure `FaceCropLayout` (`PhotosDomain/Faces/FaceCropLayout.swift`): converts the
   box to pixel-true units (`width × aspect` vs `height`), scales the image so the 1.4-margin square crop covers the
   view, centres the face, clamps the origin so the image always covers the view, and returns `nil` for unusable
   input or a box larger than the photo. `FaceCroppedPreview` now loads the preview through a shared
   `loadPreviewImage(session:…)` helper (extracted from `PreviewImage`) and lays the image out with the loaded
   image's real dimensions. `PreviewImage` now also uses the helper. The task id includes the edit's rendering digest (`d720d7f`), so an
   edited photo loads its new cover. **Tests:** `FaceCropLayoutTests` (square, landscape, portrait,
   width-larger-on-portrait, preview-size independence, edge clamp, oversized box, invalid input — 8 tests).
2. **`65bce53` — Preview compactor.** `State.scanning` is set when a scan starts, cleared together with queueing in
   one lock (`Self.add`), and `waitUntilIdle()` waits for `scanning || running || pending`. **Test:**
   `PreviewCompactionTests` (previously failing test now passes).
3. **`0627763`, `6d187aa` — Redirect safety.** `SessionDelegate` implements `urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:)`;
   `redirect(_:from:)` strips `Authorization` **and `X-Recognize-Api-Key`** (the `credentialHeaders` list) unless
   `isSameServer` holds (same lowercase host, same scheme, same effective port; `http→https` also allowed for 80→443
   or the same custom port). `BackgroundSessionDelegate` forwards the same delegate callback to
   `SessionDelegate.redirect`, so background uploads apply the same rule. **Tests:** `RedirectSafetyTests` (same
   server keeps both headers, https upgrade, other host loses both, other port/default port, downgrade, subdomain,
   missing source, missing target, background delegate — 9 tests).
4. **`b97dbb8` — Takeout ZIP metadata.** `ExportFiles.isSystemMetadata(_:)` skips any path component equal to
   `__MACOSX` or starting with `.`; applied to ZIP entries (before nested-ZIP handling) and to the folder enumerator.
   **Tests:** existing `TakeoutPlanTests` (zip vs folder key/items) and `TakeoutImporterTests` now pass, plus
   `systemMetadataIsNeverImportable` (`97b7a2e`).
5. **`80f275b` — 3xx handling.** `NetworkError.from(status:data:)` returns `nil` only for 2xx; a 3xx that reaches a
   caller maps to `.http(status:)` and is not transient. **Tests:** `NetworkErrorTests` (2xx nil; 300, 301, 302,
   303, 304, 307, 308 are errors; known statuses 401, 403, 404, 409, 412, 423, 429, 500, 503, 507).

## 8. Security findings

Reviewed: `HTTPClient`, `SessionDelegate`, `TrustStore`, `ServerConnection`, `Keychain`, `AppModel+Links`,
`SpotlightIndexer`, `Diagnostics`, `ManagedConfiguration`, `BackgroundUploads` and relevant tests.

- **Fixed (BUG-3, audit follow-up):** credential forwarding on redirects. The helper keeps `OCS-APIRequest` and
  other headers, strips `Authorization` and `X-Recognize-Api-Key` off-server, and does not follow a target without a
  URL (`nil`). `BackgroundSessionDelegate` applies the same rule to background uploads. Covered by 9 policy unit
  tests; not exercised against a live redirecting server.
- **Fixed (`80f275b`):** `NetworkError.from(status:data:)` returned `nil` for every 3xx, while `HTTPResponse.isSuccess`
  is 2xx only. An unfollowed redirect (e.g. a target without a URL) reached `DAVClient.send`, `PhotosAPI`,
  `DiscoverAPI`, `Uploader` and `ChunkedUpload` as success and was parsed as an empty body. 3xx is now
  `.http(status:)` and not transient; no code path used 304.
- **Positive findings (code/read tests):** cookies are disabled (`httpCookieAcceptPolicy = .never`,
  `httpShouldSetCookies = false`), URL cache disabled; Basic auth is sent pre-emptively and 401 challenges are never
  answered with stored credentials; TLS trust evaluates system trust first and only accepts a user-pinned leaf
  certificate by exact DER equality per host; untrusted certificates cancel challenges; certificate files are keyed
  by host; diagnostics redact Authorization headers; Spotlight excludes content while app lock is on and skips
  hidden/unnamed people and public-link albums; widgets show no photo when app lock is on (per README/STATUS);
  deep links go through `IncomingLink.resolve` with a user prompt for other/unknown accounts and are blocked in
  Guest Mode.
- **Suspected / to verify (not changed):**
  - Login Flow v2 browser page runs in `ASWebAuthenticationSession`/`WKWebView`; redirect handling there is system
    owned and was not exercised in this session.
  - Integration behaviour of the URLSession redirect delegate with HTTP/2 connection reuse and background sessions
    is not covered by an end-to-end test (unit-tested policy only).
  - App password and push keys in keychain use `AfterFirstUnlockThisDeviceOnly` per STATUS; not re-verified on a
    signed device.

## 9. Nextcloud API compatibility

Audited from `docs/reference/photos-server-api.md`, `photos-extended-api.md`, `nextcloud-ios-and-nextcloudkit.md`
and the client code; **not re-validated against a live server in this session** (no Nextcloud instance running,
`PHOTOS_IT_SERVER` unset; integration tests were not run).

| Area | Interface used | Notes |
|---|---|---|
| Auth | Login Flow v2, app passwords, Basic auth, OCS capabilities | Feature detection by capabilities + Photos initial state + probes |
| Timeline/index | WebDAV `SEARCH` on timeline folders, folder ETags, reconciliation walk, `nc:*` metadata props | Stock and extended servers handled; `.nomedia`, mount types, mass-delete guard |
| Previews/originals | Preview endpoint, DAV GET originals, range requests | 64/256/1024/4096 buckets; lossless previews compacted to HEIC |
| Albums | Photos API albums, album content diff, public links, collaborators, smart albums | Extended fields gated by features |
| People | Recognize DAV (`recognize/<uid>/faces/`, `unassigned-faces`, `nc:face-detections`, `nc:face-preview-image`) | Falls back to on-device Vision people when Recognize is absent |
| Tags | System tags DAV (`systemtags`, relations) | Assign/unassign, create with 409 reuse |
| Trash/delete | DAV trashbin, `If-Match` deletes, restore | Undo of deletes depends on trashbin feature |
| Sharing | OCS/DAV shares, public album token `Basic base64(token:)` | Files app interoperability for backup |

Documented requirements per README/SPEC: Nextcloud 33+, Photos app; optional Recognize, Contacts, notify_push, Tags,
Trash, Talk. The built-in compatibility matrix remains as documented in `docs/SPEC.md` / `docs/STATUS.md`; the
existing stock-server replay tests (`PhotosStoreTests/StockServerTests.swift`, fixtures for Photos 8.0.0 and master)
passed in this session (PhotosStoreTests: 223 tests, 52 suites).

## 10. People and Recognize integration

- `PeopleDirectory` has two implementations: `RecognizePeopleDirectory` (server: list people, person photos,
  unassigned faces, rename MOVE, create MKCOL, delete, remove from person, move, merge + delete source, faces in
  one photo) and `DevicePeopleDirectory` (on-device `DevicePeopleEngine`/`DeviceFaceStore`). Screens use the same
  protocol; actions are semantically distinct (remove from person vs delete person vs merge vs on-device hide).
- Missing Recognize is handled dynamically: `SessionModel.afterSyncPeople` hides the device mirror when Recognize is
  present, uses the device engine otherwise and mirrors named people.
- Person covers and photo-of-person faces use `FaceBox` fractions from the server; detection list in the info panel
  filters `clusterId ≥ 0` + non-empty title and dedupes by title (matches the web app reference).
- No server-side API was invented. Unsupported operations (e.g. "hide person" on the server) stay local and
  documented in code/UI strings.
- Face covers reload when the photo's edit changes (`d720d7f`).
- Not run: live Recognize server round trip, device people Vision tests on devices (unit tests `DevicePeopleTests`
  pass; `PhotosCoreTests` 232 tests pass).

## 11. Face crop correctness

Coordinates: Recognize boxes are fractions 0–1 of image width/height, origin top-left. On-device Vision boxes
(origin bottom-left) are converted with `topLeft(rect) = (minX, 1 − maxY, width, height)` in `FaceAnalysis`, and
`alignedCrop` works in Core Image's bottom-left space.

The **displayed cover pipeline** was wrong and is fixed:

```
server box (x, y, w, h fractions)  +  loaded preview pixel size (W, H), aspect a = W/H
        │
        ▼
box in height units: w_h = w · a ,  h_h = h
crop side: s_h = 1.4 · max(w_h, h_h),  s_w = s_h / a        (square in pixels, 1.4 margin)
crop centre: cx = x + w/2 ,  cy = y + h/2                   (fractions)
displayed height: q = max(ViewW, ViewH) / s_h
displayed width:  q · a
origin = (ViewW/2 − cx·q·a, ViewH/2 − cy·q)                (clamped to cover the view)
        │
        ▼
Image frame (q·a × q) offset by origin, clipped to cover view
```

Before: `scale = 1 / (1.4·max(w,h))` on view size only; on a 4:3 photo at x=0.75 this put a face centre 0.595 × tile
width off the intended centre (derivation: error = `(cx − 0.5)(a − 1)·F` with `F = P / side`). Round-trip tests
cover the same box at 56 px and 420 px (same normalized region), landscape/portrait, and edge clamping.
Live overlay alignment inside the viewer (if any) was not changed; `FaceCroppedPreview` is used in People tiles,
the info panel and year-in-review people rows.

## 12. Photo library performance

Code review notes (architecture):

- Timeline reads only from SQLite via `GridModel`; sectioning is off the main actor; grid updates are coalesced
  (per `docs/STATUS.md` and `GridModelTests`).
- `PreviewCache` uses in-memory LRU (`MemoryImageCache`) with a byte limit (`defaultMemoryLimit`: 48–120 MB on iOS,
  200 MB on Mac/visionOS), disk cache per account with sharded folders, batched LRU touch writes (`touchDelay` 5 s,
  `touchInterval` 24 h), trimming every 2,000 downloads, importance tiers and protected sets.
- `ImagePipeline` coalesces concurrent requests, cancels loads nobody waits for, prioritises visible content and
  uses `PreviewCompactor` to convert large lossless previews to HEIC at background priority while idle.
- Faces, labels (ContentLabeler), similarity, EXIF indexing run in background tasks and store only derived data.
- Potential follow-up: measure cold/warm launch, first page, grid scroll, preview cache hit rate and memory on a
  10k/100k library (commands in `scripts/measure-performance.sh`), since none of these were measured here.

### Synthetic 100 000-item measurements (Debug, unoptimised)

Conditions: this Mac (arm64e), macOS 27.0 (26A428), Xcode 27.2 (27B52), package tests built and run in Debug
(`swift test --skip-build --filter ...`), synthetic SQLite library of 100 000 items generated by `SyntheticLibrary`
in `LargeLibraryPerformanceTests`; local SSD; no other heavy work running. These are **Debug, unoptimised** numbers
from unit tests, not Release/app launch or UI measurements. They are useful to compare changes and to catch a
query that falls back to a scan; they are not absolute user-facing timings.

| Measurement | Result (Debug) |
|---|---|
| Initial index of 100 000 items (store only, pages of 1000) | 17.86 s |
| Upsert of a 1000-row page: into an empty index / at 100 000 | 176.4 ms / 180.1 ms (no growth) |
| Re-upsert of an unchanged 1000-row page | 10.7 ms |
| Upsert of a changed 1000-row page (etag, favourite, caption) | 182.6 ms |
| Database file for 100 000 items | 65 MB |
| Timeline, full grid rows (`gridItems(.all)`) | 233.8 ms |
| Timeline, lightweight rows (`timelineRows(.all)`) | 86.2 ms |
| Grid details of 200 visible tiles (`gridMedia`) | 0.6 ms |
| Grid rows: photos / videos / favourites / place | 252.4 ms / 24.5 ms / 12.0 ms / 3.1 ms |
| Search: place "berlin" (≈1 % of library) / caption / year filenames / `2019/07` / two-letter prefix | 3.7 ms / 0.8 ms / 10.5 ms / 1.5 ms / 15.6 ms |
| Search: text matching every row / no match | 303.6 ms / 0.1 ms |
| Memories: on this day / on this day + trips + year in review | 3.3 ms / 164.7 ms |
| Map cells: world / Europe / city (49 361 geotagged items) | 10.2 ms / 8.6 ms / 0.8 ms |
| Album of 5 000 items: first write / unchanged read again | 278.2 ms / 29.7 ms |
| Reconcile: whole walk of pages of 2000 / old full-table snapshot | 274.1 ms / 361.6 ms |
| Delete all (`deleteAll`) | 518.6 ms |
| `GridModel` 100k: build / resection / change detection / upload diff | 57.9 ms / 21.2 ms / 25.9 ms / 31.1 ms; 2 921 sections |
| Tile cache: 100 000 tiles in 250 month files, 525 MB, written | 452.4 ms |
| Tile cache: random lookup + decode, 5 000 samples of 100 000 | 0.109 ms per tile |
| Disk cache: read + decode at 231 px (no tile) | 0.487 ms per tile |

Commands: `swift test --skip-build --filter 'LargeLibraryPerformanceTests|modelPerformance100k'` (2 tests, 28.9 s)
and `PHOTOS_TILE_PERF=1 swift test --skip-build --filter TileCacheTests/measureLookups` (1 test, 3.8 s); the numbers
are printed as `PERF` lines. Both passed. An optimised Release run was not done; the suite notes that a Release run
needs every test target to compile in release.

Not measured: cold/warm launch, time to first photo, scroll frame pacing, viewer latency, memory footprint, network
traffic, sync duration against a server. Those need the app and a server (`scripts/measure-performance.sh`).

## 13. Caching improvements

- **Preview compaction reliability:** the scan/idle race fix (`65bce53`) makes the one-time conversion pass
  deterministic and avoids returning from `waitUntilIdle()` before earlier lossless files are queued. In production
  behaviour is unchanged (the scan still converts PNG/TIFF/BMP previews ≥ 1024 px to HEIC when smaller, keeps alpha
  and modification dates, skips JPEG).
- Existing cache isolation verified by reading code: cache directories live under the account directory, tile cache
  under `tiles/`, keys include file ID, ETag (or `0`), bucket; offline-pinned items can be protected from trim.
- `PreviewCache.store` writes atomically; compactor checks the file still exists before `replaceItemAt`. A very
  narrow race (a new preview stored at the same URL while compaction runs) could overwrite with HEIC of the same
  logical preview; not observed, left as a note.

## 14. Memory measurements

Not measured in this session. Budgets are defined in code (`PreviewCache.defaultMemoryLimit`, `MemoryPressurePolicy`,
cache budgets in `CacheBudgets.swift`) and covered by unit tests; no Instruments or device profiling was run. The
100 000-item synthetic run kept the database at 65 MB on disk; process memory was not sampled. The 100 000-tile
cache occupies 525 MB on disk in 250 month files by design (it is evicted by the cache budget).

## 15. Network measurements

Not measured. No live server was available; network unit tests (DAV/OCS/upload/redirect policy/certificate
rejection) ran with stubs. Transfer volume, request counts and latency require the integration environment
(`scripts/test-server.sh` + `Integration*` tests, nightly workflow). The synthetic store and tile measurements in
§12 are local and involve no network.

## 16. Native Apple design improvements

Two frontend improvements from the repository's open issues were implemented in `d73fc32`:

- **Issue #46 — compact Library view picker.** On iPhone, iPad and Vision Pro the floating Years · Months · Days ·
  All Photos segmented control (about a third of a phone's width) is now a compact capsule with short labels
  ("Years · Months · Days · All"), a soft pill on the chosen level, and the standard glass material with a solid
  fallback under Reduce Transparency or Increase Contrast (`chromeGlass`). VoiceOver and the UI tours still get
  "All Photos"; the Mac keeps its native segmented toolbar picker. The picker logic is unchanged (same zoom model,
  ladder, morph and remembered level).
- **Issue #47 — "My Photos" / "All Photos" switch.** When partner folders are in the timeline, the Library toolbar
  shows a scope menu: "My Photos" leaves the shared (partner) folders out, "All Photos" shows them again. It drives
  the existing account-scoped partner setting (`showInTimeline`), so the index stays intact and switching is
  instant; the active state is also visible as the smaller "Without partner photos" filter chip. Without partner
  folders the menu is hidden, because both scopes would be identical.
- Limitation: "All Photos" includes the shared folders the user added under Settings › Partner sharing (the app does
  not index arbitrary received shares); shared albums remain in Shared.

**iPhone Photos pass (2026-12-21).**

- **Search tab start screen** (`ad455f5`, `36893e3`, `273fb4d`): instead of the short hint with two buttons, the
  Search tab now offers recent searches (one grouped card; tap runs, × removes, Clear all), quick filters Favorites
  and Videos, a horizontal row of people with circular face portraits (named, more photos first), a horizontal row of
  album covers, and wrapping chips (`FlowLayout`) under Places, Categories (on-device labels, capitalised, de-duplicated,
  at most 12 per group), Tags, Cameras and Lenses. A tap starts the search with that filter. A library with nothing to
  suggest yet keeps the short hint on the living wash. Suggestion rows have a tinted icon tile, the name and their
  kind. A filter change ticks with the system's selection haptic. Unit tests: `SearchLandingTests` (section order,
  limits, label clean-up, people and album ordering, empty landing).
- **Editor** (`4cc8474`): on iPhone the editor's navigation bar no longer shows the title, which the system cut to
  "E…" beside Cancel, undo, redo, More and Done (`.toolbar(removing: .title)` on iOS; the Mac keeps its window title).
  The Filters tool now shows each filter as a small preview of the photo with its name below, like Presets; previews
  are rendered off the main thread at 160 px when the tool opens (`updateLookThumbnails`, `FiltersPanel`), the chosen
  filter has an accent ring.
- **Album cards** (`870c47c`): album, smart album and Favorites cards show the cover with the title in bold and the
  count (owner, place) in the secondary colour below it, as Apple Photos does, instead of a glass caption plate over
  the photo. A depth cover keeps its title on the artwork; its card then only shows the details. Favorites marks a
  photo's cover with a small heart badge; sharing badges moved their accessibility label to the card. `CaptionPlate`
  remains on the Places map card in Collections.
- **Typography** (`870c47c`, `36893e3`): the shared `Typography` styles for years, figures and counts, and the bespoke
  big numbers in year in review, then and now, free up space and the import summary, use System Font (SF Pro) with
  tabular digits instead of SF Rounded; avatar initials and depth-cover titles keep rounded.
- **Collections** (`870c47c`): Utilities and Backup rows now sit in one grouped card like a Settings page.

**No screens were viewed in this session** (no simulator runtime, device or live server), so these are verified by
unit tests, lint and the macOS/iOS/visionOS compilers only, not by eye. The rest of the existing design (SwiftUI per
platform, native toolbars/tabs/menus, `NavigationSplitView`, Liquid Glass-era APIs, SF Symbols, system materials,
zoom transitions, accessibility modifiers) is unchanged from the earlier passes; the earlier face-cover crop fix
(`FaceCroppedPreview`) remains verified by layout math and unit tests, not by eye.

## 17. Platform-specific functionality

Existing per STATUS/docs: iOS/iPadOS (sidebar, multi-window, drag & drop, Live Activity, widgets, App Intents,
Spotlight, Share Extension, background upload), macOS (menus, shortcuts, compare, insights, native grid), visionOS
(window + Memory Room), tvOS (TV app, Top Shelf, slideshows, iPhone setup, QR login), watchOS (photo of the day,
on this day, complication). This session validated the **macOS app build** (`xcodebuild`, unsigned) with `BUILD
SUCCEEDED`, and after the frontend pass the **generic iOS and visionOS app builds** (`generic/platform=iOS`,
`generic/platform=visionOS`, unsigned, device SDK) also succeeded. macOS unit tests ran; no simulator, device, tvOS
or watchOS build and no UI run was possible on this machine.

## 18. Offline functionality

Reviewed in code/STATUS: metadata is local (SQLite per account); outbox queues favourite, album, tag, metadata,
delete, archive changes and replays with backoff; offline originals and Smart Offline are managed by
`OfflineManager`/`SmartOfflineManager`; widgets and extensions read the App Group. No offline end-to-end run was
performed this session. Tests covering outbox/offline paths in `PhotosStoreTests`, `PhotosCoreTests` and
`PhotosBackupTests` pass.

## 19. Upload functionality

Backup uses PhotoKit asset listing with change tokens, a per-account ledger, server matching by name/size/date and
checksums, chunked uploads and background URLSession/ExtensionKit uploads; Files-app auto-upload history avoids
duplicates. The Takeout import (a different upload path) had the metadata-file bug fixed in `b97dbb8`. No upload
against a real server or device was run; backup unit tests (238 tests) pass.

## 20. Accessibility

Not audited in this session. Existing UI tests reportedly run Apple's accessibility audits per README/STATUS; no
VoiceOver, Dynamic Type, contrast or keyboard checks were executed here. The new face-crop layout has no
accessibility impact (decoration only; labels are on the surrounding tile).

## 21. Localization

No new user-visible strings were added. New code comments are English; new test files carry SPDX headers. Existing
string catalogs were not changed. `scripts/xcstrings-comments.py` and localization docs were not run.

## 22. Automated test results

Environment: macOS 27.0 (build 26A428), arm64e, Xcode 27.2 (27B52), Swift package tests run with `swift test`
(build already done with `swift build --build-tests`).

| Test target | Result |
|---|---|
| PhotosModelTests | ✅ 19 tests / 5 suites |
| PhotosDomainTests | ✅ 462 tests / 74 suites (incl. 8 new `FaceCropLayoutTests`) |
| PhotosNetworkingTests | ✅ 118 tests / 29 suites (incl. 9 new `RedirectSafetyTests`, 3 `NetworkErrorTests`) |
| PhotosStoreTests | ✅ 224 tests / 52 suites (full run 2026-12-21) |
| PhotosBackupTests | ✅ 238 tests / 31 suites after `b97dbb8` (was ❌ 15 issues before; full run 2026-12-21) |
| PhotosCoreTests | ✅ 235 tests / 56 suites (full run 2026-12-21; incl. keychain fallback tests) |
| PhotosAppUITests (package-level) | ✅ 339 tests / 62 suites (full run 2026-12-21; incl. `SearchLandingTests`, `LibraryToolbarTests`, `GridModelTests` updates) |
| PhotosMediaTests | ✅ 270 tests / 54 suites (full run 2026-12-21, 8.7 s); the former AVFoundation film-export stall is fixed by `VideoWriting` (§29). Focused film suites (23 tests / 5 suites) passed 3 runs in a row. |

Focused regression runs (after the audit and 3xx fixes): `FaceCropLayoutTests` 8/8, `PreviewCompactionTests` 5/5,
`RedirectSafetyTests` 9/9, `NetworkErrorTests` 3/3, `TakeoutPlanTests` 3/3; `PhotosDomainTests`, `PhotosNetworkingTests`
(118 tests after the 3xx change) and `PhotosBackupTests` were re-run in full and pass.
`swift-format lint --strict` on all changed files: clean. After the iPhone frontend pass (`ad455f5`–`273fb4d`):
`PhotosAppUITests` 344 tests / 62 suites passed (28.1 s), `swift-format lint --strict` on the changed files clean,
`scripts/xcstrings-comments.py --check` reports 0 keys without a comment (new keys "Find", "Categories",
"Remove from recent searches: %@" with translator comments).

After the 2026-12-21 native pass: full `PHOTOS_SKIP_PERFORMANCE=1 swift test` passed **1,905 tests in 365 suites**
(PhotosModelTests 19/5, PhotosDomainTests 462/74, PhotosNetworkingTests 118/29, PhotosStoreTests 224/52, PhotosBackupTests
238/31, PhotosCoreTests 235/56, PhotosMediaTests 270/54, PhotosAppUITests 339/62; EXIT 0). Focused film suites
(`FilmExporterTests|FilmLookFilterTests|ThenAndNowMediaTests|FilmScoreSynthTests|FaceTimeLapseTests`: 23 tests in 5
suites) passed three runs in a row in about 6.3 s each, after the writer fix; before it, the full run hung in that area for
7+ minutes with `swiftpm-testing-helper` idle. `swift-format lint --strict` clean on all changed Swift files;
`scripts/xcstrings-comments.py --check` reports 0 keys without a comment.

Performance tests: `LargeLibraryPerformanceTests` + `GridModelTests.modelPerformance100k` passed (2 tests, 28.9 s);
`TileCacheTests.measureLookups` with `PHOTOS_TILE_PERF=1` passed (3.8 s); numbers in §12.

**Not run:** integration tests (`PHOTOS_IT_SERVER` not set), UI test bundles (`UITests`, `UITestsTV`), simulator or
device runs (no simulator runtime installed), app/UI performance tests (`scripts/measure-performance.sh`), REUSE
lint, full repository lint.

## 23. Build validation

- `swift build --build-tests` (PhotosKit, macOS 27): ✅ succeeded.
- `xcodegen generate`: ✅ project generated.
- `xcodebuild -project NextcloudPhotos.xcodeproj -scheme NextcloudPhotos -destination 'platform=macOS'
  -derivedDataPath /tmp/photos-dd CODE_SIGNING_ALLOWED=NO build`: ✅ **BUILD SUCCEEDED** (warnings: hardened
  runtime disabled with ad-hoc signing as noted by Xcode). Re-run after the audit fixes (`6d187aa`, `d720d7f`):
  ✅ **BUILD SUCCEEDED** again; re-run after `80f275b`, after `d73fc32` and after `36893e3`: ✅ **BUILD SUCCEEDED** each
  time.
- After `d73fc32`, unsigned generic device-SDK builds also succeeded: `-destination 'generic/platform=iOS'`
  ✅ **BUILD SUCCEEDED** (the first run failed on a conditional-modifier syntax error in the new picker; fixed and
  re-run) and `-destination 'generic/platform=visionOS'` ✅ **BUILD SUCCEEDED** (`PHOTOS_BUNDLE_ID=com.example.nextcloudphotos.audit`).
  After the iPhone frontend pass (`4cc8474`, `273fb4d`): generic iOS ✅ **BUILD SUCCEEDED**, generic visionOS (after
  `36893e3`) ✅ **BUILD SUCCEEDED**.
- Simulator and device runs and tvOS/watchOS builds were not run: no simulator runtime is installed, the destination
  list shows only physical devices and placeholders, and device runs need signing credentials.

## 24. Remaining limitations

- The former intermittent `PhotosMediaTests` stall (AVFoundation writers with idle CoreMedia threads) is addressed in
  `VideoWriting`: inputs are marked `expectsMediaDataInRealTime`, frames use the polled `appendImmediately` with a 20 s
  bound and finishing is bounded at 30 s, so a stalled encoder throws instead of hanging the export. Three focused film
  runs and the full package run passed after the change. The timeout paths themselves (an encoder that never recovers)
  are not exercised by a test.
- No end-to-end checks against a live Nextcloud / Recognize server; API compatibility relies on existing tests and
  documented reference research.
- Upstream issues and pull requests were inspected (§28). Issues #47 and #46 were implemented locally in `d73fc32`
  (unit-tested, built for macOS/iOS/visionOS, not viewed); the upstream issues remain open because nothing was pushed.
  Dependabot PR #48 (GRDB 7.12.1) was merged upstream as `9d75c9c` on 2026-12-21 and `origin/main` was merged into
  `fix/audit-r13` as `a0f1961`; issues #46 and #47 are still open upstream (local commits not pushed).
  Recognize Backend PRs #24/#25/#19 are open/draft upstream.
- The frontend changes of `d73fc32` (compact picker, scope switch) were not viewed in a running app: no simulator
  runtime, device or live server was available. The scope switch covers partner folders added in Settings › Partner
  sharing, not arbitrary received shares.
- The iPhone frontend pass (`ad455f5`–`273fb4d`: Search start screen, editor bar and filter thumbnails, album cards
  below covers, SF Pro numerals, grouped Utilities) was not viewed in a running app either. The Xcode accessibility
  audit was not run on these screens; the new start screen stands on the system background (text in system colours,
  44-point chip targets, rows and titles wrap at accessibility text sizes), but that is a static review, not an audit.
- The 2026-12-21 native pass (bottom-anchored grid, system login/welcome/empty states, removed animated backgrounds)
  is unit-tested and built for the iOS simulator. The follow-up on 2026-12-24 added the order contract (`GridOrder`),
  fixed albums/Similar Photos ordering, resize anchoring on tile-side changes, cancellation in `VideoWriting.finish`
  and the debug keychain cross-store case, and ran iPhone 17 simulator UI tours (`ChromeTourTests` selection/activity/
  screens, `PhoneTourTests` selection, `LevelsTourTests`, `ToolbarsTourTests`) against the local test server: all
  passed. Login/welcome spacing and the accessibility audit of the new bottom bar are still not viewed.
- The AppKit `bottomOffset` change (layout content height instead of `max(frame, layout)`) is not exercised by a
  macOS UI test; only the shared `GridAnchor.offset` math is unit-tested.
- Face-crop change was verified by geometry tests, not visually on a device/simulator. `FaceCroppedPreview` now owns
  its preview loader next to `PreviewImage` (two owners of preview loading); the loading lifecycle and edit digest
  match, but a shared component would remove the duplication.
- `PreviewCompactor.scanOnce` writes the one-time `UserDefaults` marker before the conversion queue drains
  (pre-existing); quitting in between loses the one-time pass. A narrow `PreviewCache.store` vs compactor replace
  window is also unguarded.
- Performance measurements are Debug, unoptimised, synthetic 100 000-item package tests on this Mac; no Release
  run, no app launch/scroll/viewer measurement, no Instruments memory profile and no network measurements were done.
  The comparison numbers in `docs/PERFORMANCE.md` were not re-run.
- Local branch `fix/audit-r13` is not pushed; no PR was opened.

## 25. Completed tasks by priority and backlog

| ID | Priority | Task | Status |
|---|---|---|---|
| BUG-1 | P1 | Face covers cropped with photo aspect ratio | ✅ fixed `89a3623`, edit refresh `d720d7f`, 8 tests |
| BUG-2 | P1 | Preview compactor scan/idle synchronization | ✅ fixed `65bce53`, test passes (`97b7a2e` removes sleep) |
| BUG-3 | P0 | Strip Authorization and X-Recognize-Api-Key on cross-server redirects; background uploads use the same rule | ✅ fixed `0627763`, `6d187aa`, 9 tests |
| BUG-4 | P1 | Skip macOS metadata in Takeout ZIP import | ✅ fixed `b97dbb8`, test `97b7a2e`, 238 tests pass |
| REL-1 | P1 | Intermittent AVFoundation hang in PhotosMediaTests | ✅ fixed in `VideoWriting` (real-time inputs, polled append with 20 s bound, 30 s finish bound); full suite and 3 focused film runs pass |
| BUG-5 | P2 | Unfollowed 3xx responses were treated as success by `NetworkError.from` | ✅ fixed `80f275b`, 3 tests |
| SEC-1 | P2 | Review 3xx handling in `NetworkError.from` per call site | ✅ done (BUG-5, `80f275b`); redirect integration test still proposed |
| TEST-1 | P1 | Run integration suite against test server + iOS simulator build | 🟡 iOS simulator build and UI tours run on 2026-12-24; integration suite against the test server still open |
| GH-1 | P2 | Inspect GitHub issues, PRs and Recognize Backend PRs | ✅ done (§28): PR #48, issues #46/#47, recognize_backend #24/#25/#19 |
| UP-1 | P2 | Issue #47: "My Photos" / "All Photos" library switch | ✅ implemented `d73fc32` (Library scope menu over the account partner setting; hidden-partner query test; UI not viewed; covers partner folders only) |
| UP-2 | P2 | Issue #46: compact view picker like Apple Photos | ✅ implemented `d73fc32` (short-label capsule on iPhone/iPad/Vision Pro; short-label test; Mac keeps segmented picker; UI not viewed) |
| DEP-1 | P3 | Dependabot PR #48: GRDB 7.12.0 → 7.12.1 | ✅ merged upstream as `9d75c9c`, merged into branch as `a0f1961` |
| REC-1 | P2 | Recognize Backend PR #24/#25: smart-face-recognition grouping | ✅ reviewed — DAV output format unchanged, no client change needed; monitor cluster provider |
| PERF-1 | P1 | Measure launch, first page, scroll, memory on 1k/10k/100k library | 🟡 synthetic 100k store/cache Debug run done (§12); app launch/scroll/memory still proposed |
| PERF-2 | P2 | Repeat 100k store measurements in a Release (optimised) build | ⬜ proposed |
| PPL-1 | P2 | Live Recognize round-trip for rename/merge/delete/unassigned faces | ⛔ blocked: no server |
| A11Y-1 | P2 | Run accessibility audits on changed/target screens | ⛔ blocked: no UI run |
| UX-1 | P2 | Visual check of face covers on 4:3, 3:4, 1:1 photos | ⛔ blocked: UI change not viewed |
| UX-2 | P2 | Visual check of the iPhone frontend pass (search start screen, editor, album cards, SF Pro numerals, grouped Utilities) | ⛔ blocked: no simulator runtime or device; built and unit-tested only |
| UX-3 | P2 | Visual check of the 2026-12-21 native pass (bottom-anchored grid, summary levels, native login/welcome/empty states) | 🟡 simulator build, launch, screenshots and selected UI tours checked on 2026-12-24; full visual review and accessibility audit still open |
| BUG-6 | P1 | Many-read crash in `ImagePipeline`/caches (closure-carrying lock) | ✅ fixed with `LockedClosure`, 300,000-read regression test |
| BUG-7 | P1 | Lost debug login (keychain vs. development file store) | ✅ fixed with fallback, migration and stale-copy removal; `MissingLoginTests`, `KeychainFallbackTests` pass |
| CACHE-1 | P2 | Guard `PreviewCache.store` vs compactor replace race | ⬜ proposed (narrow) |

## 26. Recommended next steps

1. Keep an eye on the bounded video writer: simulate an encoder that never recovers to cover the 20 s/30 s timeout
   paths, and consider isolating film-export tests in CI if a platform regression returns.
2. Run `scripts/test-server.sh` and the `Integration` tests; exercise Recognize People flows and Takeout import
   against real data.
3. Build and visually verify on iOS/iPadOS simulator: face covers on People/Info panel with landscape and portrait
   photos; then run the UI smoke tests and accessibility audits.
4. Measure the app with `scripts/measure-performance.sh` (macOS Debug build; an iOS simulator when a runtime is
   installed) and with the integration server; repeat `LargeLibraryPerformanceTests` in a Release build.
5. Add an integration test for redirects (same host https upgrade, cross-host) against a live server.
6. Visually review the new compact picker and My/All Photos switch on an iPhone/iPad simulator or device, then run
   `LevelsTourTests`, `FeelTourTests`, `ReadmeScreenshots` and an accessibility audit (the "All Photos" button name
   was kept stable for these tours); check Dynamic Type at accessibility sizes. Also view the 2026-12-21 pass: the
   populated Search start screen with recent searches, people, albums and chips, the iPhone editor's bar and filter
   thumbnails, and album cards with captions below the cover (and the Xcode accessibility audit on them).
7. ~~Update GRDB to 7.12.1 (PR #48)~~ — merged upstream as `9d75c9c` and into the branch as `a0f1961`; full test
   run passed.
8. Run the UI tours and accessibility audits on the 2026-12-21 native pass screens and the bottom-anchored grid
   (iPhone/iPad simulator and Mac), including a very short library and a library with one photo.

## 27. Exact reproduction commands

```sh
# Environment
xcodebuild -version                      # Xcode 27.2, Build 27B52
sw_vers                                  # macOS 27.0, Build 26A428

# Package build + tests
cd Packages/PhotosKit
swift build --build-tests
swift test --skip-build --filter 'FaceCropLayoutTests|PreviewCompactionTests|RedirectSafetyTests|NetworkErrorTests|TakeoutPlanTests'
swift test --skip-build --filter PhotosDomainTests
swift test --skip-build --filter PhotosNetworkingTests
swift test --skip-build --filter PhotosBackupTests          # failed before b97dbb8, passes after
swift test --skip-build --filter PhotosAppUITests           # 344 tests / 62 suites after 273fb4d (LibraryToolbarTests, SearchLandingTests incl.)
swift test --skip-build --filter PhotosStoreTests           # 224 tests / 52 suites after d73fc32 (PartnerTimelineTests incl.)
swift test --skip-build --filter PhotosMediaTests           # may stall in AVFoundation tests; passes in ~7.5 s when it completes

# Synthetic 100 000-item measurements (Debug; prints PERF lines)
swift test --skip-build --filter 'LargeLibraryPerformanceTests|modelPerformance100k'
PHOTOS_TILE_PERF=1 swift test --skip-build --filter TileCacheTests/measureLookups

# Lint changed files
xcrun swift-format lint --strict --configuration .swift-format \
  Packages/PhotosKit/Sources/PhotosDomain/Faces/FaceCropLayout.swift \
  Packages/PhotosKit/Sources/PhotosAppUI/Common/PreviewImage.swift \
  Packages/PhotosKit/Sources/PhotosAppUI/Discover/ItemsScreen.swift \
  Packages/PhotosKit/Sources/PhotosAppUI/Timeline/LibraryZoomLevels.swift \
  Packages/PhotosKit/Sources/PhotosAppUI/Timeline/LibraryFilterMenu.swift \
  Packages/PhotosKit/Sources/PhotosAppUI/Timeline/TimelineScreen.swift \
  Packages/PhotosKit/Sources/PhotosMedia/PreviewCompaction.swift \
  Packages/PhotosKit/Sources/PhotosNetworking/HTTP/HTTPClient.swift \
  Packages/PhotosKit/Sources/PhotosNetworking/HTTP/HTTPTypes.swift \
  Packages/PhotosKit/Sources/PhotosNetworking/Upload/BackgroundUploads.swift \
  Packages/PhotosKit/Sources/PhotosBackup/Import/ExportFiles.swift \
  Packages/PhotosKit/Tests/PhotosDomainTests/FaceCropLayoutTests.swift \
  Packages/PhotosKit/Tests/PhotosNetworkingTests/RedirectSafetyTests.swift \
  Packages/PhotosKit/Tests/PhotosNetworkingTests/NetworkErrorTests.swift \
  Packages/PhotosKit/Tests/PhotosAppUITests/LibraryToolbarTests.swift \
  Packages/PhotosKit/Tests/PhotosStoreTests/PartnerTimelineTests.swift

# macOS app build (unsigned)
xcodegen generate
xcodebuild -project NextcloudPhotos.xcodeproj -scheme NextcloudPhotos -destination 'platform=macOS' \
  -derivedDataPath /tmp/photos-dd CODE_SIGNING_ALLOWED=NO build

# Generic iOS and visionOS builds (unsigned, device SDK; no simulator runtime needed)
xcodebuild -project NextcloudPhotos.xcodeproj -scheme NextcloudPhotos -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/photos-dd-ios CODE_SIGNING_ALLOWED=NO \
  PHOTOS_BUNDLE_ID=com.example.nextcloudphotos.audit build
xcodebuild -project NextcloudPhotos.xcodeproj -scheme NextcloudPhotos -destination 'generic/platform=visionOS' \
  -derivedDataPath /tmp/photos-dd-vision CODE_SIGNING_ALLOWED=NO \
  PHOTOS_BUNDLE_ID=com.example.nextcloudphotos.audit build

# Integration tests (not run here; needs a server)
scripts/test-server.sh /tmp/photos-test-server 8089
PHOTOS_IT_SERVER=http://127.0.0.1:8089 PHOTOS_IT_USER=admin PHOTOS_IT_PASSWORD=admin \
  swift test --no-parallel --filter Integration
```

## 28. Upstream issues and pull requests (inspected 2026-12-20)

Source: GitHub REST API reads on 2026-12-20 (no comments beyond the PR/issue bodies, no push). On 2026-12-21 PR #48 was
rechecked (`CLEAN`, all checks green) and merged upstream as `9d75c9c`; `origin/main` was fetched and merged into the
local branch (`a0f1961`). Issues #46 and #47 remain open upstream.

**nextcloud/photos-apple, open:**

- **PR #48** (dependabot, 2026-12-06): bump GRDB.swift 7.12.0 → 7.12.1 in `Packages/PhotosKit`. **Merged upstream as
  `9d75c9c` on 2026-12-21** (squash) and merged into `fix/audit-r13` as `a0f1961`; the upstream changes are GRDB
  performance/read-only-mode fixes. Full package test run passed afterwards.
- **Issue #47** (SchBenedikt, 2026-12-02, labels "0. Needs triage", "enhancement", assigned karlitschek): switch
  between "My Photos" (a dedicated Nextcloud folder with its subfolders) and "All Photos" (all accessible photos,
  including shared folders) directly from the main library.
  **Implemented locally in `d73fc32`** (UP-1): a Library toolbar scope menu shown while partner folders are in the
  timeline, driving the account-scoped partner setting (`showInTimeline`); "My Photos" hides partner photos,
  "All Photos" shows them again without a fetch. Unit tests cover the scope mapping and the hidden-partner query.
  Limitation: "All Photos" covers the folders added under Settings › Partner sharing, not arbitrary received shares
  (the app indexes only timeline, archive and partner folders); shared albums stay in Shared. UI not viewed; the
  upstream issue stays open because nothing was pushed.
- **Issue #46** (SchBenedikt, 2026-12-02, "Needs triage", "enhancement", assigned karlitschek): a more compact view
  picker like Apple Photos' navbar.
  **Implemented locally in `d73fc32`** (UP-2): iPhone, iPad and Vision Pro show the zoom levels as a compact glass
  capsule with short labels (Years · Months · Days · All); VoiceOver and the UI tours keep "All Photos"; the capsule
  falls back to a solid surface with Reduce Transparency or Increase Contrast. The Mac keeps its native segmented
  toolbar picker. Tested by short-label unit tests and macOS/iOS/visionOS builds; UI not viewed; upstream still open.

**nextcloud/recognize_backend, PRs by SchBenedikt (all open, none merged):**

- **PR #24** "feat(face): use smart-face-recognition for production face tasks" (open, not draft): replaces the
  InsightFace production provider with `smart-face-recognition` (RetinaFace-only, `min_confidence = 0.6`,
  explicitly filtered; output format unchanged: normalised box, score, angle, L2-normalised 512-dim vector) and
  adds an external grouping bridge writing `oc_recognize_face_clusters` / `cluster_id` (threshold 0.37, margin
  0.05, `core_min_size` 3, `min_cluster_size` 2, minimum box size 0.03). It names `clusterFaces.provider=external`
  from nextcloud/recognize#1670 as the supported way to disable built-in PHP clustering. It reports fixing
  false positives on maps, charts, logos and documents (RetinaFace-only instead of automatic MTCNN/OpenCV/dlib
  fallbacks).
- **PR #25** (draft, stacked on #24): benchmark documentation only; 1,383 high-resolution images, 475 anonymised
  identities, 1,380 / 1,383 main faces assigned with the new pipeline, false-positive analysis.
- **PR #19** (draft): face evaluation and benchmark suite, including an experimental kNN graph grouper on 100,000
  faces (not production).

**Impact on the Apple client:** none of these changes the DAV/Recognize interfaces the app consumes (face boxes as
normalised top-left fractions, cluster IDs, titles, face previews). The app already renders the stored box
faithfully after the `FaceCropLayout` fix and keeps correction actions semantically distinct. No client change is
required for PR #24; monitor whether an external cluster provider changes cluster IDs (cached people must follow
server IDs, which they do via `clusterId`). False-positive detections stay a server-side concern; the app does not
hide small or blurry faces. Status: reviewed, no app code change (REC-1).

## 29. Native pass 2026-12-21 (working tree, uncommitted)

On top of the local branch and the merge of upstream PR #48 (`a0f1961`), the working tree carries one native / Apple
Photos pass plus two earlier uncommitted fixes from this branch. Nothing is pushed or committed.

### 29.1 Apple Photos order and bottom anchoring

- `GridModel` takes the queries' newest-first items and reverses them once; `items`, section ranges and the index by id
  are in display order (oldest first, newest at the bottom). Section ids ascend with time, so `sectionChange` merges
  old and new sections in one pass; `position(ofIndex:)` and placeholder lookup use binary search.
- `TimelineSkeleton.completed` places placeholders before the loaded items: leading placeholders for the older part of
  the oldest loaded month and older month sections in front, oldest first. `TimelineSections`, `TimelineSkeleton`,
  `GridMotion` (date pill looks towards newer days for a moment's title, hand-over direction), `GridScrubber` tick
  comments and `YearBoundaryTicker` follow the new order.
- The grid opens at its bottom (`scrollToBottom`/`placeAtBottomIfNeeded` in `PhotoGridScrolling+UIKit/AppKit`).
  `GridCore.anchorItem(isAtBottom:)` returns no anchor at the bottom so the grid stays on the newest photos when they
  arrive; `firstVisibleItem` serves Handoff, zooming out and pinch anchors instead. Resize/rotation keeps the top
  photo or pins the bottom (`resizeAnchor`/`resizePinsBottom`). Batch updates scroll back to the bottom when pinned
  there. `LibrarySummary` is built from the display-order items; the summary levels, `LibrarySummaryView` and
  `LibraryZoomModel` open at their newest cards and remember the selected bucket; the grid's `isAtBottom` decides
  whether zooming into the levels starts at the newest card.
- `PhotoGridHeader+UIKit` lays out header height changes without a redundant restore; `MediaGridScreen` opens the
  slideshow at the newest photo when nothing is selected.
- `LibrarySummaryView` no longer computes `buckets.map(\.id)` on every render (it would allocate on every scroll tick);
  it now observes `buckets.count` for the empty-to-filled transition.
- AppKit `bottomOffset` uses the layout's content height (falling back to the frame) so a library shorter than the
  clip view counts as at its bottom (at the top), matching `GridAnchor.offset` and the UIKit grid.

### 29.2 System surfaces instead of animated decoration

- `LivingPalette` keeps only `.blend`; wash/hero palettes, `WelcomeWall`/`WelcomePhotoWall`, the login glass card and
  the animated `.livingEmptyBackground()` are removed. Empty states, first-run steps, the backup offer, the login and
  the welcome use `Design.groupedBackground` and `Design.cellBackground`; `LaunchWelcome` is the app icon and greeting
  on `.regularMaterial`; `LaunchReveal` fades a plain background cover once per process.
- `LoginView` is one centred column: first-run dots, icon, title, description, labelled native server field, prominent
  login button, inline error banner, shared-account suggestions and the QR/link disclosure on a static `LoginBackground`
  (grouped background plus a faint accent radial glow).
- `SearchScreen`, `MediaGridScreen`, `AlbumsScreen`, `BackupOnboarding` and `FirstRun` switch to `.emptyStateBackground()`.
  SPEC §17.6.1–17.6.3 and the accessibility note in §20 were updated.

### 29.3 Video writer stall (root cause and fix)

- Analysis of a hung full test run (7+ minutes, `swiftpm-testing-helper` at 0 % CPU) with `sample` showed CoreMedia
  `videocompression` and `formatwriter.qtmovie` threads waiting on semaphores and no Swift frames running: an
  `AVAssetWriter` fed offline frames in bursts had stopped accepting data. Apple reports the same class of hang for the
  new `PixelBufferReceiver` API, and a documented workaround for offline writers feeding bursts is
  `expectsMediaDataInRealTime = true`.
- `PhotosMedia/VideoWriting.swift` adds three shared steps used by `FilmExporter`, `ThenAndNowMedia` and
  `LivePhotoEffects`: `prepare(_:)` sets `expectsMediaDataInRealTime`; `append(...)` polls
  `appendImmediately(_:with:)` with a 20 s per-frame deadline, cancellation check and writer error propagation;
  `finish(_:)` awaits `finishWriting` through a once-only gate with a 30 s timeout that cancels the writer and throws.
- Result: three focused film-suite runs (23 tests / 5 suites) passed in about 6.3 s each and the full package run
  passed (1,905 tests / 365 suites).

### 29.4 Crash and login fixes carried in the same working tree

- `LockedClosure` (new, PhotosMedia) replaces locks that stored closures in `ImagePipeline`, `PreviewCache`,
  `PreviewCompaction` and `DevicePreviews`, avoiding a Swift runtime crash after many image reads;
  `LoadPathTests.manyReadsKeepTheStackSmall` (300,000 reads) guards it.
- `Keychain` shares the debug development store, takes missing items over from the keychain/file store and removes
  stale copies, so the debug login survives relaunches; tests in `MissingLoginTests` and `KeychainFallbackTests` pass.

### 29.5 Checks

- `PHOTOS_SKIP_PERFORMANCE=1 swift test` (PhotosKit): 1,905 tests in 365 suites passed, EXIT 0 (full package, macOS 27).
- Focused film tests 3× green before the full run; `swift-format lint --strict` green for all changed Swift files;
  `scripts/xcstrings-comments.py --check Packages/PhotosKit/Sources/PhotosAppUI/Resources/Localizable.xcstrings`:
  0 keys without a comment.
- Generic iOS Simulator build, simulator install/launch and selected iPhone 17 UI tours (`ChromeTourTests`,
  `PhoneTourTests.testSelectionAndContextMenu`, `LevelsTourTests.testLevelsMorph`, `ToolbarsTourTests`) ran on
  2026-12-24; accessibility audits and a macOS UI run were not run. Full package run after the audit fixes:
  `PHOTOS_SKIP_PERFORMANCE=1 swift test` 1,907 tests in 363 suites across the run, all passed.

# Performance macOS (plans/01 M7.4)

Budgets, method and measured values for the Mac app. Measured on 23.11.2026, MacBook with Apple M4 Pro, 24 GB, macOS 27.2.1,
Xcode 27.2, Debug build (the hosted tests run the Debug configuration).

## Budgets and results

| Budget | Limit | Measured | Result |
| --- | --- | --- | --- |
| Cold start to the list with a cache | < 1 s | 11.6 ms median, 20.0 ms max (7 runs, 5 000 cached messages) for the model path, see "What is not in the number" | met |
| Switch between messages whose body is cached | < 100 ms | 17.1 ms median reader model, 19.6 ms median with the web view (39 switches); the first switch after a warm-up took 107 ms | met |
| Memory with 50 000 cached messages | < 400 MB | 48 MB footprint of the app process after opening the account and paging five pages down (44 MB before) | met |
| Local search over 50 000 cached messages (M4.3) | < 100 ms | median 3.5 ms over nine queries (Release 3.2 ms); the slowest query has a median of 12.8 ms, the slowest single sample 22.9 ms (7 runs each), see "Shared model" | met |
| 10 000 cached messages scroll without hitches (M3.2) | no frame over 16 ms (Instruments, Release) | model path only: first page 1.0 ms (Release), every older page 1.7 ms median, 2.4 ms max (Release; before the fix 42.7 ms median, 86.4 ms max); frames not measured, see "Shared model" | met on the model path, frames open |

The first three budgets were met without changes. The last two were measured on 24.11.2026 with the package tests of the shared
model (see "Shared model"); the search budget is met, the list paging cost is over a frame and was not optimised here (this change
only adds measurements).

## Method

The tests are `apps/macOS/TarleMailTests/PerformanceTests.swift` (XCTest, in the app process of the hosted tests). Each test
prints one `PERF` line with all samples; the budget is asserted on the median.

```bash
xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-macOS -destination 'platform=macOS' \
  -only-testing:TarleMailTests/PerformanceTests | grep '^PERF'
```

The fixture is a real SQLite database in a temporary container (not in memory), filled through `AccountStore` with messages
spread over ten folders, a signed-in account whose key is in the in-memory credential store, and the sync states set, so the
first sync pass after opening is a delta pass like after any restart. The network is the fake server of the UI tests.

- **Cold start to the list** (`testColdStartToTheListWithACache`): per run a new `AppModel` opens the account (`restore()`), a
  `MailWindowModel` attaches to it and the clock stops when the first page (100 rows) of All Inboxes is in `list.rows`.
  The cache has 5 000 messages (the Mac default per folder).
- **Message switch** (`testSwitchingBetweenCachedMessages`): 40 messages of about 20 KB HTML with cached bodies. The time of
  `ReaderModel.open(emailId:)` until the state is `loaded` (read from the cache, sanitise, render), then the same plus
  `MailWebController.show` until `loaded()` (the real `WKWebView` loaded the page). A first message is opened as warm-up.
- **Memory** (`testMemoryWithFiftyThousandCachedMessages`): 50 000 messages in ten folders, account opened, first page
  listed and five more pages loaded with `loadOlder()`. `phys_footprint` of the process, which is what Activity Monitor shows
  as Memory.

Signposts for Instruments: category `performance` of subsystem `com.tarle.mail` has the intervals `Restore` (account opened
from the cache, `AppModel.restore()`) and `MessageSwitch` (a message opened in the reader). Use the os_signpost or Points of
Interest template with the app launched from Xcode (Profile).

## What is not in the number

- **Cold start** counts from the creation of the models to the rows in the model. Process launch, the dynamic loader, the
  SwiftUI scene and the first frame are not in it: a hosted test starts inside a running app. Before a release, check
  the launch with Instruments (App Launch template) on a Release build with a filled cache and note the value here. The model
  path leaves more than 980 ms for it.
- **Message switch** ends when the page is loaded, not when the next frame is drawn. WebKit paints in its own process.
- **Memory** is the footprint of the app process. The WebKit processes (`com.apple.WebKit.WebContent`) of the reader are
  separate processes and not in it; the 5 000 per folder default of the Storage tab keeps the cache near what the test uses
  per folder. The process also holds the test code and what the seeding left behind, so the figure is an upper bound.
- The first message after a start pays for the renderer and the web content process (107 ms in the run above, the second
  message after the warm-up). Later switches are about 20 ms.
- Measured on a fast machine; the budgets leave a factor of five or more. A run on an older Mac or in a Release build is
  not part of this file yet.

## Shared model: list over 10 000 mails and local search over 50 000 (24.11.2026)

The list model (`MessageListModel`, `TMFeatures`) and the local search (`AccountStore.search`, the FTS5 index of `TMStore`) are
shared code, so they are measured in the package, without an app, a window or a network. The numbers apply to the Mac and the
iPhone app alike (`docs/perf/ios.md` refers here). They are timings of the model path on this Mac, not frame times and not
device numbers.

```bash
TM_PERF=1 swift test --package-path shared/TarleMailKit --filter Performance                              # Debug
TM_PERF=1 swift test --package-path shared/TarleMailKit -c release -Xswiftc -enable-testing --filter Performance  # Release
```

The tests (`shared/TarleMailKit/Tests/TMFeaturesTests/PerformanceTests.swift`) are off without `TM_PERF=1`, because seeding
takes a while (50 000 mails: 14.5 s Debug, 7.8 s Release). They print `PERF` lines with the median, the 95th percentile, the
maximum and the sum of all samples (`ContinuousClock`). Only the search is asserted (median below 100 ms per query).

Fixture: mails like those of the hosted tests (300 senders, 20 topics, an about 170-character preview, 4 KB). The list fixture is 10 000
mails in one inbox of an in-memory store with the model of the hosted tests (fake services, no network). The search fixture is
50 000 mails in an on-disk database (`AccountStore(directory:)`, WAL) with 5 000 body texts of about 1.4 KB; the FTS index covers
sender, recipients, subject, preview and body.

| Measurement | Debug | Release |
| --- | --- | --- |
| List: first page of 100 rows (`reload()`, 7 runs) | 2.26 ms median, 4.64 ms max | 1.02 ms median, 1.56 ms max |
| List: older page (`loadOlder()`, 99 pages), before: reload from the top | 94.0 ms median, 175.0 ms p95, 184.8 ms max | 42.7 ms median, 80.5 ms p95, 86.4 ms max |
| List: older page (`loadOlder()`, 99 pages), after: page appended | 2.76 ms median, 3.42 ms p95, 3.58 ms max | 1.69 ms median, 2.40 ms p95, 2.44 ms max |
| List: older page, pages 50 to 100 (5 000 to 10 000 rows), before / after | 134.2 / 3.12 ms median | 62.1 / 2.01 ms median |
| List: scroll through all 10 000 rows, sum of the 99 pages, before / after | 9.3 s / 0.27 s | 4.1 s / 0.17 s |
| Store: 100-row window by keyset cursor at any depth (100 windows) | 2.21 ms median, 2.92 ms max | 1.64 ms median, 2.43 ms max |
| Search `message` (every mail matches, 50 hits kept) | 10.8 ms median, 19.0 ms max | 10.4 ms median, 22.9 ms max |
| Search `lorem ipsum` (every preview matches) | 12.8 ms median | 12.5 ms median |
| Search `filler paragraph realistic` (5 000 bodies) | 6.2 ms median | 5.9 ms median |
| Search `invoice` (one mail in twenty) / `quarterly plan` / `budget rev` | 3.3 / 3.4 / 3.5 ms median | 3.0 / 3.1 / 3.1 ms median |
| Search `sender 17` / `number 41729` (one hit) / `zzzznomatch` | 4.6 / 1.0 / 0.1 ms median | 4.3 / 1.0 / 0.1 ms median |
| Search, all nine queries together (63 samples) | 3.5 ms median, 12.9 ms p95 | 3.2 ms median, 12.5 ms p95 |
| `SearchModel.queryChanged` (parse, index, filter): `invoice` / `from:sender21 invoice` | 6.4 / 3.7 ms median | 4.6 / 1.9 ms median |
| `SearchModel.queryChanged`: `subject:quarterly is:unread` / `has:attachment budget` | 7.1 / 7.1 ms median | 4.7 / 4.8 ms median |

What the numbers say:

- **Search is far below 100 ms** in both builds, also for the worst case in which every mail matches and the newest 50 are
  sorted out of 50 000.
- **Paging costs one store window at any depth.** Before the fix `MessageListModel.loadOlder()` raised its limit by one page and
  called `reload()`, which read all rows again from the top and rebuilt every `MessageRow`: 43 ms at the start of the scroll and
  62 ms (median) deep in it, in Release, over the 16 ms of a frame. Now a page that the cache already holds is read after the last
  row read (keyset cursor) and its rows are appended to the existing ones: 1.7 ms median in Release, 2.0 ms deep in the list
  (pages 50 to 100), 2.8 ms and 3.1 ms in Debug. A page the server added is still followed by a full read, because rows the sync
  adds can sort between rows already shown; that read costs the network call anyway.
- Reading 100 rows takes 1.0 ms in Release, so the first screen after opening a mailbox is not the problem.

## Open

- **Frames of the Mac list** while scrolling 10 000 mails (M3.2 acceptance 1): needs Instruments (Animation Hitches or Time
  Profiler) on a Release build with a cache of 10 000 mails; not done. The model numbers above are the part that does not need
  the window.
- Search on an older Mac or with a cold SQLite page cache (the runs above are warm, 7 runs each, the first one included in the
  maximum).
- Re-run of the hosted tests of 24.11.2026 for comparison with the table at the top (same Mac, Debug): cold start 12.0 ms
  median (27.3 ms max), memory 75 MB footprint with 50 000 cached messages (71 MB before opening), message switch 16.3 ms with the
  reader model and 18.5 ms with the web view (median). The footprint is higher than the 48 MB of 23.11.2026; the cause was not
  investigated (the figure includes the test process, see "What is not in the number").

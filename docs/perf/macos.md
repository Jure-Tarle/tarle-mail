# Performance macOS (plans/01 M7.4)

Budgets, method and measured values for the Mac app. Measured on 23.11.2026, MacBook with Apple M4 Pro, 24 GB, macOS 27.2.1,
Xcode 27.2, Debug build (the hosted tests run the Debug configuration).

## Budgets and results

| Budget | Limit | Measured | Result |
| --- | --- | --- | --- |
| Cold start to the list with a cache | < 1 s | 11.6 ms median, 20.0 ms max (7 runs, 5 000 cached messages) for the model path, see "What is not in the number" | met |
| Switch between messages whose body is cached | < 100 ms | 17.1 ms median reader model, 19.6 ms median with the web view (39 switches); the first switch after a warm-up took 107 ms | met |
| Memory with 50 000 cached messages | < 400 MB | 48 MB footprint of the app process after opening the account and paging five pages down (44 MB before) | met |

No budget was missed, so nothing was optimised.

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

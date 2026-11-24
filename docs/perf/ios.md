# Performance and energy iOS (plans/02 I11.4)

Method and budgets for the iPhone and iPad app. **Nothing has been measured on an iOS device or simulator yet.** The shared model (list over 10 000 cached mails, local search over 50 000) has been measured on the Mac with the package tests; those numbers apply to the iPhone app because it runs the same code, and are listed below and in `docs/perf/macos.md`. For iOS itself there are no hosted performance tests and no signposts in the app (`Performance.swift` exists only under `apps/macOS`). This file says what has been measured, what can be measured without a device, what needs one, and what the budgets are. Date: 24.11.2026, branch `agent/2026-11-22-native-apps`.

## Budgets

`plans/02` gives iOS no numeric speed or memory budget. It gives behavioural limits for background work and data, listed first. The macOS budgets of `plans/01` M7.4 are listed after them as proposed targets; the owner has to confirm them for the iPhone before they count as budgets.

### Limits fixed by the plan and the code

| Limit | Value | Where |
| --- | --- | --- |
| Live updates (EventSource) in the background | none: the connection stops when no scene is in the foreground | plans/02 I7.2, `App/AppActivity.swift` (`SyncEngine.stop()`) |
| Background refresh | `BGAppRefreshTask`, earliest 15 minutes after the last run, the system decides when; one delta sync and one outbox pass per account per run | plans/02 I7.4, `App/AppActivity.swift:38`, `:122` |
| Silent push (`content-available`) | one run of the same work, capped at 20 seconds | `App/AppActivity.swift:148` |
| Offline cache default | 30 days and 2 000 mails per folder (choices 7 to 365 days, 500 to 5 000 mails) | plans/02 I7.1, `Offline/StoragePreferences.swift:39-40` |
| Attachment prefetch | Never, Wi-Fi only, or Wi-Fi and mobile data; default is a setting, not a measurement | `Offline/AttachmentPrefetcher.swift` |
| Large upload on mobile data | a notice above 50 MiB | `Drive/DriveTransfers.swift:23` |
| Upload part size | 64 MiB | plans/02 I8.3 |
| Share Extension | stays under the extension memory limit: copies files to disk and does not load them into memory | plans/02 I5, `apps/iOS/ShareExtension/ShareViewController.swift` |

### Proposed targets (from plans/01 M7.4, to confirm)

| Budget | Target | Note |
| --- | --- | --- |
| Cold start to the list with a cache | < 1 s | Measure on the oldest supported iPhone, Release build, with a cache of 2 000 mails per folder (the iOS default), not 5 000. |
| Switch between messages whose body is cached | < 100 ms | Conversation open, not a push. |
| Memory | < 400 MB footprint | The macOS figure assumes 50 000 mails, which the iOS defaults never reach. A smaller iPhone target (the system kills a foreground app far below 400 MB on small devices) needs a decision. |
| Background work | no figure | I11.4 asks for the effort to be measured and written down, not for a limit. Set one after the first measurement. |

## Measured: shared model on the Mac (24.11.2026)

`MessageListModel` and `AccountStore.search` are shared with the Mac app (`TMFeatures`, `TMStore`). They were measured with the package
tests (`TM_PERF=1 swift test --package-path shared/TarleMailKit --filter Performance`, Debug and Release, MacBook M4 Pro; method,
fixture and the full table in `docs/perf/macos.md`, section "Shared model"). These are timings of the model path, not frame times,
and a Mac is faster than an iPhone, so read them as a floor and as a relative number between builds. The iOS cache default is 2 000
mails per folder; 10 000 and 50 000 are the plan's upper cases (plans/01 M3.2 and M4.3, plans/02 I3.2).

| Measurement | Debug | Release |
| --- | --- | --- |
| First page of 100 rows, cache of 10 000 | 2.26 ms median | 1.02 ms median |
| Older page of 100 rows (`loadOlder()`), cache of 10 000, 99 pages, before (reload from the top) | 94.0 ms median, 184.8 ms max | 42.7 ms median, 86.4 ms max |
| Older page of 100 rows (`loadOlder()`), cache of 10 000, 99 pages, after (page appended) | 2.76 ms median, 3.58 ms max | 1.69 ms median, 2.44 ms max |
| Older page, rows 5 000 to 10 000, before / after | 134.2 / 3.12 ms median | 62.1 / 2.01 ms median |
| Local search, 50 000 mails, nine queries, 63 samples | 3.5 ms median, 19.0 ms max | 3.2 ms median, 22.9 ms max |
| Local search, slowest query (every mail matches), 50 hits | 10.8 ms median | 10.4 ms median |

Reading: the search is far below the 100 ms of M4.3. Paging a long list used to cost more than a frame (16 ms) per page,
because `loadOlder()` reloaded and rebuilt all rows shown so far. It now appends the page from the cache and costs about one store
window (1.7 ms Release) at any depth, so the 8 ms of a 120 Hz screen on ProMotion devices is also met on the model path.
**Open:** the same paging on a device.

## What can be measured without a device

On the iOS simulator (Xcode 27, `iPhone 17e`), with the fake server of the UI tests (`-uiTesting`, no network):

1. **Model path timings in hosted tests**, as `apps/macOS/TarleMailTests/PerformanceTests.swift` does: a real SQLite database in a temporary container filled through `AccountStore`, a signed-in account in the in-memory credential store, then time the open of the account to the first page of the list and the open of a message to the loaded state, and take the median of several runs. This does not exist for iOS yet (the list and search part is covered by the package tests above). It measures the shared code (`TMStore`, `TMFeatures`), not the iOS views, and it gives a relative number between builds, not a figure for a real iPhone.
2. **Signposts and Time Profiler.** Add an `OSSignposter` (subsystem `com.tarle.mail`, category `performance`, as in the macOS file) around account restore and message open, then profile in the simulator with the **Points of Interest** (or **os_signpost**) and **Time Profiler** templates.
3. **Allocations and Leaks** templates in the simulator: memory growth while paging a long list, opening and closing 100 conversations, and the web view of the reader (WebKit content processes are separate and not in the app's footprint).
4. **Network** (HTTP traffic instrument or the `Network` template): count requests and bytes of one foreground sync, one background-refresh run (trigger it by hand, see below), a push-less idle period and an attachment prefetch. The simulator shares the Mac's network, so these counts say how much the app asks, not what the cellular modem costs.
5. **Disk**: size of the account directory after a sync with the default limits (`Offline/StorageManager.swift` reports used space; read the same figure).
6. **Hang and animation checks** with the **Animation Hitches** template on the simulator for list scrolling, only as a first look; the simulator's GPU does not predict a device.

How to trigger a background refresh without waiting: pause the app in the debugger and run `e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"<bundle id>.refresh"`; works in the simulator and on a device.

## What needs a device (open)

| Measurement | Template or tool | Status |
| --- | --- | --- |
| Energy of a day of background use, and of one background-refresh run | **Energy Log** and **Activity Monitor** (device only), a day of normal use with a real account | **open**, no value |
| Mobile data use per day (foreground, background, push) | **Network** template plus the system's Settings › Mobile Data per app, over several days | **open**, no value |
| Cold start | **App Launch** template, Release build, device off the charger and restarted | **open**, no value |
| Message switch and list scrolling | **Animation Hitches** and **Time Profiler** on the oldest supported iPhone | **open**, no value |
| Memory footprint | **Allocations**, or Xcode's memory gauge, on the smallest supported iPhone | **open**, no value |
| Whether the system runs `BGAppRefreshTask` at all and how often | Console logs over days, or MetricKit (`MXMetricManager`, not wired in) | **open**, no value |
| Push to display latency, decryption in the Notification Service Extension | needs APNs (owner's team and key) | **blocked**, no value |
| Upload of 1 GiB continuing in the background | needs the background `URLSession`, which is in progress (24.11.2026), and a device | **open**, no value |

Record each value here with the device, iOS version, build configuration and date, the way `docs/perf/macos.md` does, when it exists.

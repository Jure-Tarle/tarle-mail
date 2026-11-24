# Security review, 24.11.2026

Review of the whole diff of the branch `agent/2026-11-22-native-apps` (plans/04 Q7: `security-review` over the full diff), run on 24.11.2026 before the release checks. Reviewed: macOS app, iOS app, share and notification extensions, `shared/TarleMailKit`.

**Verdict: CHANGES_REQUIRED.** Three findings, all fixed on the branch; the fixes are listed below with the commit that holds them. Nothing is open from this review. A re-review of the three fixes is not part of this record.

## Findings

| # | Severity | Finding | Fix | Evidence |
| --- | --- | --- | --- | --- |
| 1 | BLOCKING | Sign-out left account files behind: the attachments cache, Drive staging copies, the `ComposeVault` drafts including their backup, and on macOS the Drive security-scoped bookmarks and the compose snapshots. Only the database and the key were removed. | `7428011`, merged as `78df0d4` (T55): sign-out first runs an app hook (`AppEnvironment.onSignOut`), then removes the whole account directory. iOS hook `SignOutCleanup` stops Drive transfers, discards the composers and drafts of the account and removes its attachment copies. macOS hook stops Drive transfers and removes the compose snapshots and bookmarks of the account. Other accounts keep their data. | `shared/TarleMailKit/Sources/TMFeatures/AppEnvironment.swift:216` (hook) and `:219` (`removeItem` of `configuration.directory(for:)`); `apps/iOS/TarleMail/App/AppContainer.swift:136`, `apps/iOS/TarleMail/App/SignOutCleanup.swift`; `apps/macOS/TarleMail/App/AppModel.swift:48`. Tests: `apps/iOS/TarleMailTests/SignOutDataTests.swift`, `apps/macOS/TarleMailTests/SignOutDataTests.swift`, `SessionTests`, `UploadQueueModelTests`. |
| 2 | IMPORTANT | `X-Tarle-Admin-Token` was forwarded on a redirect to another origin. Only `Authorization` was removed there, but `URLSession` keeps custom headers on redirects. | `8ad446e`: every credential header is removed when the origin changes (`RequestDelegate.credentialHeaders` = `Authorization`, `X-Tarle-Admin-Token`). | `shared/TarleMailKit/Sources/TMNetworking/RequestDelegate.swift:71` and `:77`. Test: `crossHostRedirectDropsTheAdminToken` in `shared/TarleMailKit/Tests/TMNetworkingTests/TMNetworkingTests.swift:33`. |
| 3 | IMPORTANT | The iOS notification actions (Archive, Mark as Read, Reply) could be used from a locked device. | `8ad446e`: all three actions have `.authenticationRequired`. | `apps/iOS/TarleMail/Notifications/NotificationCenterClient.swift:56`, `:58`, `:60`. |

Both commits are on the branch (`git log` checked on 24.11.2026): `78df0d4` "Merge T55 (sign-out removes all account data)" with `7428011`, and `8ad446e` "Drop the admin token on cross-origin redirects; notification actions need an unlocked device".

## Checklist plans/04 Q4

| # | Item | Result |
| --- | --- | --- |
| 1 | No plaintext secrets or personal content in logs | PASS |
| 2 | No remote image loading without explicit permission | PASS |
| 3 | An unknown send answer does not lead to a blind resend | PASS |
| 4 | Permission check for every mutation | PASS on the client. The server enforces the same rules in the web repo; this review did not cover that code. |
| 5 | Cache deletion after sign-out | FAIL, fixed (finding 1) |
| 6 | Long mailboxes, HTML, large attachments, unusual names, time zones, bad networks | PARTIAL: time zones and performance were not covered by the review |

## macOS notification actions

The macOS notification actions were not flagged and are unchanged. In `apps/macOS/TarleMail/Notifications/SystemNotificationCenter.swift` the actions Archive, Mark as Read and Reply (text input) are created without options (lines 17 to 26), so they carry neither `.authenticationRequired` nor `.foreground`. The delegate (`didReceive`, line 75) hands the action to `NotificationActionHandler`, which changes the mailbox through the outbox. Archive and Mark as Read need no text; Reply sends the typed text without the undo delay. macOS has no lock-screen action path like iOS: the notification actions are shown by Notification Center on the unlocked desktop, and the review found no equivalent of finding 3 there. That statement comes from reading the code and the platform behaviour; it was not tried with a locked Mac. The same check on a real locked Mac is part of the manual release checks.

## Not covered

- Server-side enforcement of scopes, admin token and mailbox permissions (web repo, `mail-tarle`).
- Time zones and performance (Q4.6), see `docs/perf/`.
- Push (APNs) and the Notification Service Extension with a real key: not built against a server yet (needs the owner's team and APNs key).

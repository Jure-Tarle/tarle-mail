# Contract run against a local server (plans/03 S11, plans/04 Q1)

Run of 24.11.2026 on branch `agent/2026-11-22-native-apps` plus the R6 changes, MacBook with Apple M4 Pro, macOS 27.2.1,
Xcode 27.2. Server: the web repo (`~/VSCode/mail-tarle-native`, branch `native-api`) as `npm run dev` on port 3000 with
Miniflare (local D1 and R2), started by `scripts/contract-server.sh start`, no internet and no secrets. The full log is
`.agent/evidence/contract-live.log` (not committed). How to run it: `docs/contract-tests.md`.

```sh
scripts/test-contract.sh          # start (or reseed), swift test --filter Contract, log, stop what it started
```

## Run of 29.11.2026

Branch `agent/2026-11-22-native-apps` at `6946934`, web repo `native-api` at `037f14c`. Server started by hand on port 3100
(port 3000 was taken; the procedure is in `docs/contract-tests.md`), seeded with `CONTRACT_PORT=3100
CONTRACT_PERSIST_DIR=.contract/state3100 scripts/contract-server.sh seed`.

**138 tests in 14 suites, 0 failures, 1 known issue** (the passkey-only answer, B13). The usage and `loadOlder` known issues
of 24.11.2026 are fixed (R8). New: `Contract.routes` (`ContractRouteTests`) walks every method of every native `/api/v1`
route: 158 cases for 401 with an unknown key, 154 for 403 without the route's scope (admin routes: an admin's key without
an admin token), 52 for 400 with a malformed JSON body. Two server answers differ from the rule and are recorded in the
test: `POST /api/v1/send` answers a key without the scope with 401 (the route also serves the public API with API keys),
and `POST /api/v1/messages/{id}/unsubscribe` takes an optional body. The run found one server defect, fixed in the web repo
(`037f14c`, B16): the Drive item update and the link toggle answered an empty or unreadable body with 200, and the link
toggle switched a public link off on it.

## Result of 24.11.2026

**135 tests in 12 suites, 0 failures, 3 known issues** (tests that record a server or client gap and stay green). A second
run on the same, unreseeded server passed the same way, so the suites leave the fixtures as they found them.

| Suite (target) | Tests | Result |
| --- | --- | --- |
| `Contract.me` (TMServerAPITests): me, admin session, step-up, devices | 14 | passed |
| `Contract.settings`: profile, compose, switches, remote content, mailbox settings, routing rules, remote-image proxy | 18 | passed |
| `Contract.contacts` | 9 | passed |
| `Contract.mailExtras`: snooze, lists, counts, scheduled send, follow-ups, templates, notes, unsubscribe, sender details, save to Drive | 18 | passed |
| `Contract.drive`: browse, folders, trash, bulk, sharing, link, upload (1 part, 2 parts of 64 MiB, resume, abort), download | 14 | passed |
| `Contract.adminUsers` (`admin:users`) | 11 | passed |
| `Contract.adminDomains` (`admin:domains`, domain routing rules) | 8 | passed, see "Not coverable locally" |
| `Contract.adminSystem` (`admin:system`) | 8 | passed with 1 known issue (usage) |
| `ContractJMAPTests` + `ContractJMAPWriteTests` (TMJMAPTests): session, mailboxes, queries, identities, blobs, event source, threads, change feeds, keyword and folder writes, moves, search snippets, unknown key | 21 | passed |
| `ContractAuthTests` + `ContractTOTPTests` (TMAuthTests) | 12 | passed with 1 known issue (passkey-only answer, B13) |
| `Contract.sync` (TMSyncTests): first pass into an empty store, second pass, paging | 2 | passed with 1 known issue (`loadOlder`) |

Every `/api/v1` route group has a success case, a 401 (a key the server never issued), a 403 (a device key that carries only
`jmap`, or, for the admin groups, a missing, made-up or insufficient admin token) and a validation error (400, or the
documented 404 and 409 for ids and states). The 403 of `GET /api/v1/me` cannot be provoked: a device key always has `jmap`.

## Mismatches and gaps found

1. **Client: `GET /api/v1/admin/system/usage` does not decode** (`TMServerAPI`, `UsageOverview`). The server sends
   `billing.elapsedDays` and the `day` of the cost curves as fractions (`17.62`, the part of the current day that has
   passed); the model reads both as `Int`, so the call always fails with `HTTPError.decoding`. Recorded in
   `ContractAdminSystemTests.providersUsageAndBillingDay` with `withKnownIssue`; the test fails when the model is fixed, as a
   reminder to remove the wrapper. Fix: `Double` for both fields.
2. **Client: `SyncEngine.loadOlder` leaves holes** (`TMSync`). The first pass caches the newest page plus the older siblings of
   its threads. `loadOlder` continues after the oldest cached message, which a sibling can push to the very end: with the
   fixture inbox 157 of 348 messages were cached, the oldest cached message was the last one on the server, 191 messages
   before it were missing, and further pages added nothing. Recorded in `ContractSyncTests` with `withKnownIssue`
   (intermittent, because it depends on the data). Fix: page by position or by the cursor of the first gap, not by the oldest
   cached message.
3. **Known and decided (B13):** `POST /api/auth/device` answers 401 for a passkey-only account, not 403 with the passkey hint
   (`ContractAuthTests.passkeyOnlyAccountCannotUseThePassword`, unchanged).

## Not coverable locally

- **Creating accounts, mailboxes and aliases** (`POST /api/v1/admin/accounts`, `…/admin/mailboxes`, `…/aliases`) sets up
  routing at Cloudflare. The local server has no Cloudflare credentials and answers 502 (`CLOUDFLARE_TOKEN or CF_API_KEY is not
  configured`). The suites check that answer and do the rest of the account and mailbox calls on fixture accounts and
  fixture mailboxes (rename and restore, settings, storage, ownership, access, step-up grants).
- **Domain routes that call Cloudflare** (`POST …/domains/check`, connecting a domain, repairs, receiving setup) are only
  checked for their request validation.
- **Webhook delivery tests** (`…/webhooks/{id}/test`, retries) and **backup creation** need a public host or a backup store.
- **Remote images** need the internet: the suites check the refusals (400) and the 401 only.
- The audit log of a freshly seeded server is empty, so `auditLogs` and `activity` are checked for paging and decoding only.

## Fixtures and the script

- The B11 fixtures give no admin a second factor, but the admin session needs a TOTP code (`403 totp_required`). Without it no
  admin route can be called. `scripts/contract-server.sh seed` therefore sets the documented fixture secret
  (`NATIVETESTSECRETNATIVETESTSECRET`) on `admin@example.com` (primary admin: `admin:users`, `admin:domains`, `admin:system`)
  and on `delegated-admin@native.test` (`admin:users` only) in the disposable database under `.contract/state`.
  `requireSecondFactor` stays off, so the device login is unchanged. Suggestion for the web repo: let `/api/seed/native` do
  this itself.
- `.contract.env` now also carries the `drive` and `nodrive` accounts, the user ids, the primary admin (`TM_ADMIN_*`), the
  domain ids, the snoozed and scheduled message, the templates, the catch-all rule and the Drive fixture ids.
- The device login and the admin session allow 10 attempts a minute for the whole server. The suites cache one key per account
  and scope list and wait out a 429 once, so a full run takes about two minutes.
- Cancelling a scheduled send puts the message in Drafts, which would change the 500 of the fixture mailbox that
  `ContractJMAPTests` compares; the scheduled-send suite therefore uses the `shared-full-access` mailbox.
- Deleting and restoring an account re-enables it, so the suite puts the `disabled` account back to disabled; run
  `scripts/contract-server.sh seed` before a run if a run was interrupted.

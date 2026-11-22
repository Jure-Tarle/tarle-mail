# Native app test fixtures

Dev-only seed data for the contract and end-to-end tests of the native macOS and iOS apps. It extends the
demo seed (`/api/seed`) and covers every account kind, permission level and data shape the app plans need
as a test precondition. Everything uses made-up `.test` addresses and test-only secrets.

## Run it

With the dev server running on port 3000:

```sh
npm run db:seed:native
```

This is `curl -X POST http://localhost:3000/api/seed/native`. The response is JSON with every id,
credential and count (see "Output"). Two variants:

- `POST /api/seed/native?reset=1` first removes everything the fixtures created, then seeds. Use it for a clean
  slate between test runs. It never touches the demo admin or any other data.
- Without `reset`, running it again changes nothing that exists, and puts the accounts, grants and recovery
  codes back to their documented state if a test changed them.

The route returns `403` when `NODE_ENV=production`, like `/api/seed`.

The seed creates the demo admin `admin@example.com` (password `demo-password-change-me`) when it is missing.
That account owns the two fixture domains and the shared mailboxes. The 18 demo messages of `/api/seed` are not
added, so the native seed can run any number of times without duplicating them.

## Accounts

All password accounts use the password `native-test-password`. Every account has a personal mailbox
`<name>@native.test`.

| Key | Email | What it tests |
| --- | --- | --- |
| `user` | `user@native.test` | The normal user. Owns the 500-message mailbox, folders, aliases, templates, the snoozed message and the scheduled send; holds the four shared-mailbox grants and one Drive share. |
| `delegatedAdmin` | `delegated-admin@native.test` | Admin with `canManageUsers` but not `canManageDomains` (and not primary admin): admin screens that depend on the delegated rights. Has one Drive share (edit). |
| `mfa` | `mfa@native.test` | TOTP enabled and `requireSecondFactor`: the device login returns a challenge. Also has 3 recovery codes. |
| `passkeyOnly` | `passkey@native.test` | No password (`password_hash` is the `!passkey-only` sentinel), so password sign-in always fails. Has one stored passkey. |
| `disabled` | `disabled@native.test` | `disabled = 1`: sign-in must be refused. |
| `drive` | `drive@native.test` | Drive on, owner of the Drive fixtures (below). |
| `noDrive` | `nodrive@native.test` | Drive off: the `drive` scope must not be granted. |

### Second factor

- TOTP secret (base32, SHA-1, 6 digits, 30 s): `NATIVETESTSECRETNATIVETESTSECRET`
- Recovery codes: `abcde-23456`, `fghjk-78923`, `mnpqr-45678`
- The response carries `totp.currentCode`, a code valid at the time of the call.

The passkey is a stored row only. Its public key is not a real credential, so it cannot complete a WebAuthn
assertion; it exists so the account is a valid passkey-only account (`passkey_count = 1`).

## Shared mailboxes

Owned by the demo admin, type `shared`, and granted to `user@native.test`, one per permission level:

| Mailbox | Permission of `user@native.test` |
| --- | --- |
| `shared-read-only@native.test` | `read_only` |
| `shared-send-on-behalf@native.test` | `send_on_behalf` |
| `shared-send-as@native.test` | `send_as` |
| `shared-full-access@native.test` | `full_access` |

Each holds 3 inbound messages.

## Aliases

| Alias | Mailbox |
| --- | --- |
| `user.alias@native.test` | `user@native.test` (same domain) |
| `hello@routing.test` | `user@native.test` (other domain) |
| `team@native.test` | `shared-full-access@native.test` |

## The 500-message mailbox (`user@native.test`)

500 generated messages (`nfx-msg-0001` to `nfx-msg-0500`), deterministic in content:

- 40 threads of 3 to 5 messages (replies carry `In-Reply-To` and `References`), plus standalone mail.
- Bodies: plain text; self-contained HTML; HTML with remote images (`https://images.native.test/...`), a remote link
  and a 1x1 tracking pixel (`https://track.native.test/o/...`). The user's remote-content mode is `ask`.
  The hosts do not resolve, so loading them fails by design.
- About 50 messages carry 1 or 2 attachments (PDF, PNG, text, CSV), stored in the bucket.
- Starred (every 7th), unread inbound (every 3rd), some flagged `hasUnsubscribe`, plus drafts, sent mail,
  spam and trash.
- Custom folders (colors set): `Projects`, `Projects/Alpha`, `Projects/Beta`, `Receipts`, `Receipts/2026`, `Travel`.
  The web app keeps folders flat (JMAP creates them directly under the mailbox), so the hierarchy is carried in
  the names with `/`. Inbox mail is spread over these folders.
- One snoozed message (`snoozedMessageId`, snoozed 2 days ahead).

Besides the 500: one scheduled send (`nfx-scheduled-1`, an outbound `queued` message with a job `scheduledAt` three
days ahead; nothing is enqueued, so it is never delivered) and two templates (`nfx-tpl-1`, `nfx-tpl-2`, stored as
`template` messages, as the web `/api/templates` does).

## Drive (`drive@native.test`)

| Item | Notes |
| --- | --- |
| `Documents` > `Reports` > `report.pdf` | Nested folders |
| `Documents/readme.txt`, `Photos` | Plain items |
| `Documents/big-file.bin` | 65 MiB (64 MiB + 1 MiB, so it needs two parts of the 64 MiB part size). Written as streamed multipart parts of zero bytes, so it never sits in memory; it takes 65 MiB on disk in the dev bucket. The stream upload relies on the Node dev bucket (`server/runtime/file-bucket.ts`); R2 itself needs a fixed-length stream. |
| `Shared with user (view)` | Shared with `user@native.test`, role `view`; contains `shared-note.txt` |
| `Shared with delegated admin (edit)` | Shared with `delegated-admin@native.test`, role `edit` |
| `public-note.txt` | Public link, token `nativefixturepubliclinktoken0001` |
| `trashed.txt` | In the Drive trash |

## Routing domain (`routing.test`)

Domain rules, evaluated like inbound mail (blocks first, then real mailboxes and aliases, then the fallbacks):

| Rule | Match | Action |
| --- | --- | --- |
| Block a sender | sender contains `blocked.test` | reject |
| Forward | recipient starts with `forward-` | forward to `forward-target@elsewhere.test`, keep a copy in `catchall@routing.test` |
| Sales mail | recipient starts with `sales-` | store in `sales@routing.test` |
| Catch-all | recipient `*` | store in `catchall@routing.test` |

## Output

The JSON holds `password`, `owner` (the demo admin), `accounts` (id, email, password, role, purpose and personal
mailbox id per key), `totp`, `domains`, `sharedMailboxes`, `aliases`, `bulkMailbox` (with folder ids),
`snoozedMessageId`, `scheduledMessageId`, `templates`, `drive`, `routing` and `counts` (rows per table, for
comparing two runs).

## What is not covered

- Real Cloudflare routing and sending: the domains are marked active without DNS or Cloudflare calls, like the demo seed.
- Raw MIME in the bucket: the 500 messages store bodies in the database only, so views that need the raw source
  show no headers.
- Server-side APNs push and device keys: created by the apps' own sign-in.

## Code

`src/lib/seed-native.ts` (accounts, structure, Drive, rules, reset), `src/lib/seed-native-messages.ts` (the
message generator), `src/app/api/seed/native/route.ts`, test `tests/native-fixtures.test.mjs`.

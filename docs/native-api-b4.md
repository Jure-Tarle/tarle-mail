# Native app API: settings (B4)

Routes under `/api/v1/settings/**` and `GET /api/v1/remote-images`. Every route is a thin wrapper: `authenticateNativeRequest` (see `docs/native-api.md`), then the same handler the web session route calls. The shared handlers live in `src/lib/settings/user-settings.ts`, `src/lib/settings/mailbox-settings.ts` and `src/lib/remote-images/proxy.ts`; the web routes under `/api/settings/*`, `/api/mailboxes/*`, `/api/routing-rules/*`, `/api/attachment-policy` and `/api/remote-images` call them too, so request validation, limits and stored results cannot drift.

Differences from the web routes:

- Auth is the Bearer or Basic device key. Web session cookies and the session `Origin` check do not apply.
- Scope `settings` for everything except the image proxy, which is `jmap`. A key without the scope gets `403 { "error": "Forbidden" }`, no or an invalid key `401`.
- A malformed JSON body is `400` (the web routes shared with the apps answer the same way now; before, some of them failed with `500`).
- Mailbox restriction: when the key is limited to mailboxes, a mailbox outside the list answers exactly like a mailbox the user cannot reach (`404`). Where web answers a missing right with `404`, native does as well.

## Account settings (scope `settings`)

| Route | Same as web | Notes |
| --- | --- | --- |
| `GET /api/v1/settings/profile` | new, read side of `PATCH /api/settings/profile` | `{ user: { id, email, name, resetEmail, forwardingEmail, canForwardEmail, hasAvatar } }` |
| `PATCH /api/v1/settings/profile` | `PATCH /api/settings/profile` | `{ name, resetEmail, forwardingEmail? }`; setting a forwarding address needs a Pro or Team licence (`403`) |
| `GET /api/v1/settings/profile/avatar` | `GET /api/profile/avatar` | image bytes with the web caching headers, `404` without an avatar. Upload and delete stay web only |
| `PATCH /api/v1/settings/time-zone` | `PATCH /api/settings/time-zone` | `{ timeZone: "Europe/Berlin" | null }` |
| `GET`, `PATCH /api/v1/settings/compose` | `/api/settings/compose` | `{ trackOpensDefault, undoSendSeconds }`, undo delay is 0, 5, 10, 15 or 30 |
| `PATCH /api/v1/settings/forwarding` | `PATCH /api/settings/forwarding` | `{ forwardingEmail: string | "" }`, licence required |
| `GET`, `PATCH /api/v1/settings/spam` | `/api/settings/spam` | `{ enabled }` |
| `GET`, `PATCH /api/v1/settings/trash-retention` | `/api/settings/trash-retention` | `{ days: 1..365 | null }` |
| `GET`, `PATCH /api/v1/settings/recipient-addresses` | `/api/settings/recipient-addresses` | `{ enabled }`, show full recipient addresses |
| `GET`, `PATCH /api/v1/settings/shortcuts` | `/api/settings/shortcuts` | `{ enabled }`. The web setting is one on/off switch; the app owns the key map |
| `GET`, `PATCH`, `POST`, `DELETE /api/v1/settings/remote-content` | `/api/settings/remote-content` | `GET` gives `{ mode }`, `?sender=` adds `senderAllowed`, `?senders=1` lists allowed senders; `PATCH { mode: "ask" | "new_sender" | "allow" }`; `POST` and `DELETE` take `{ sender }` |
| `GET /api/v1/settings/attachment-policy` | `GET /api/attachment-policy` | `{ maxMb, cloudThresholdBytes }`, also in `GET /api/v1/me` |
| `GET /api/v1/settings/devices` | `GET /api/devices` | the account's own device keys: `id`, `name`, `scopes`, `createdAt`, `lastUsedAt`, `pushEnabled` |
| `DELETE /api/v1/settings/devices/[id]` | `DELETE /api/devices/[id]` | revokes one of the account's own devices (the calling one included). Another account's id, or a key that is not a device key, is `404`. Its push registrations go with it |

## Mailbox settings (scope `settings`)

| Route | Same as web | Notes |
| --- | --- | --- |
| `GET /api/v1/settings/mailboxes/[id]` | `GET /api/mailboxes/[id]` | needs read access to the mailbox |
| `PATCH /api/v1/settings/mailboxes/[id]` | `PATCH /api/mailboxes/[id]` | only `displayName`, `signature`, `autoReplyEnabled`, `autoReplySubject`, `autoReplyBody`. Any other field (storage and send limits, `useAllDomains`, unknown keys) is `400`. Needs manage access (`404` otherwise, like the web). The primary mailbox's `displayName` is the account name, as on the web |
| `GET /api/v1/settings/routing-rules?mailboxId=` | `GET /api/routing-rules` | mailbox rules only, never domain rules; needs manage access |
| `POST /api/v1/settings/routing-rules` | `POST /api/routing-rules` | body is `routingRuleSchema` (`mailboxId`, `matchField`, `matchOperator`, `matchValue`, `destination` = `folder:<id>`, `forward`, `spam` or `trash`, `forwardTo`, `keepCopy`, `priority`) |
| `PATCH`, `DELETE /api/v1/settings/routing-rules/[id]` | `/api/routing-rules/[id]` | `PATCH` repeats the full body with the rule's `mailboxId`; a rule of another or a domain scope is `404` |
| `GET /api/v1/settings/mailboxes/preferences` | read side of `/api/mailboxes` | `{ mailboxIds, colors }`: the saved order and colours (`#rrggbb`) |
| `PUT /api/v1/settings/mailboxes/order` | `PUT /api/mailboxes/order` | `{ mailboxIds }`; ids the user cannot access are dropped; answers the kept list |
| `PUT /api/v1/settings/mailboxes/colors` | `PUT /api/mailboxes/colors` | `{ mailboxId, color: "#rrggbb" | null }` |

Signature HTML: the write path is the web route's: the text is trimmed and an empty signature becomes `null`; autoReplySubject falls back to `Out of office`, the body is trimmed. The server does not strip tags on write; the web app sanitises in its editor (`sanitizeEmailHtml`) before it saves or sends. Native apps must do the same (render and edit signatures through their own HTML sanitiser, or as plain text). Native and web store identical bytes for identical input (tested).

A key restricted to mailboxes only sees and changes those mailboxes. For `order`, ids outside the key are dropped from the request, and the saved positions of the mailboxes the key cannot see are kept behind the key's own.

Not in B4 (web only): password, passkeys, TOTP, app passwords, API keys, import and export.

## Remote image proxy (scope `jmap`)

`GET /api/v1/remote-images?url=<absolute http(s) url>` is `GET /api/remote-images`: same fetcher (`fetchRemoteImage`), same limits, same response headers. The scope is `jmap`, not `settings`, so every native client can show remote images without contacting the sender directly (no IP or device leak). Rules:

- Only `http` and `https`; no credentials, no port, no IP literal, no `localhost`, `.local`, `.internal`, `.test`, `home.arpa` or wildcard-DNS names; the app's own origin is refused. All `400 { error }`.
- The host's A and AAAA records must all be public (DNS-over-HTTPS), at most 3 redirects (each checked again), 10 s timeout.
- Max 5 MiB (`413`); only `png`, `jpeg`, `gif`, `webp`, `avif`, checked against the file signature, not only the `Content-Type`.
- 300 requests per minute and user, shared between web and native (`429`, `Retry-After: 60`); a failed upstream fetch is `502`.
- Responses are `Cache-Control: private, no-store`, `Content-Security-Policy: default-src 'none'; sandbox`, `X-Content-Type-Options: nosniff`. Cache locally in the app if needed.

## Tests

`tests/native-b4.test.mjs` runs the routes against in-memory SQLite: signature and auto-reply stored identically by web and v1, the limits refused on v1, routing rule create, update and delete, 403 without scope and 401 without key, `404` without manage access, mailbox-restricted keys, devices of another user, user-setting parity, the image proxy's refusals.

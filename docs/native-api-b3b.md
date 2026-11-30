# Native app API: mail extras (B3 part b)

Routes under `/api/v1` for follow-ups, templates, conversation notes, unsubscribe, sender details, open tracking and "save to Drive". Snooze, scheduled send, counts and send are documented elsewhere.

## Common rules

- Auth: `Authorization: Bearer <device key>` through `authenticateNativeRequest` (`src/lib/api/native-auth.ts`), scope `mail:extras`. Errors: `401 { error: "Unauthorized" }` without a valid key or for a disabled account, `403 { error: "Forbidden" }` when the key lacks the scope. The key is asked for the scope on every call, so a key issued without `mail:extras` needs a new sign-in with `scopes: ["mail:extras"]`.
- Same logic as the web route: each handler calls the same function as the session route (`src/lib/templates/service.ts`, `src/lib/follow-ups/actions.ts`, `src/lib/notes/actions.ts`, `src/lib/email/unsubscribe-action.ts`, `src/lib/email/message-authentication.ts`, `src/lib/bimi/message-logo.ts`, `src/lib/tracking/message-opens.ts`, `src/lib/drive/save-attachment.ts`). Request and response bodies are the web routes', so the shapes below match them.
- Mailbox access: the account's own mailbox rights decide, as on the web. A message the account cannot read is `404 { error: "Message not found" }` (`"Not found"` on `authentication` and `bimi-logo`, like the web routes), whether it does not exist or sits in another account's mailbox.
- Key mailbox restriction: a key limited to some mailboxes (`mailboxIds`) sees only those. A message in another mailbox of the same account is a 404, lists are filtered, and a template cannot be created in or changed in another mailbox.
- `409 { error, code: "MIGRATION_REQUIRED" }` appears where the web route returns it (follow-ups, notes) when a database migration is pending.

## Follow-ups

A reminder on a sent message: it comes due after `days` days and is closed once a reply arrives. `days` is a whole number from 1 up to `MAX_FOLLOW_UP_DAYS` (`parseFollowUpDays`, `src/lib/follow-ups/follow-up-utils.ts`); anything else is `400 { error: "Choose a reminder delay" }`.

| Method and path | Body | Response |
| --- | --- | --- |
| `GET /api/v1/follow-ups?mailboxId=` | none | `200 { followUps: [{ id, messageId, mailboxId, subject, toAddr, sentAt, dueAt }] }`: reminders that came due without a reply, newest first, at most 50. `mailboxId` is optional; a mailbox the account or key cannot read is `404 { error: "Mailbox not found" }`. |
| `POST /api/v1/follow-ups` | `{ messageId, days }` | `200 { followUp: { id, status, dueAt } }`. Same as `PUT /api/messages/[id]/follow-up`. |
| `POST /api/v1/messages/[messageId]/follow-up` | `{ days }` | `200 { followUp: { id, status, dueAt } }`. Arms or re-arms the reminder. |
| `PATCH /api/v1/follow-ups/[id]` | `{ action: "dismiss" }` or `{ action: "snooze", days }` | `200 { ok: true }`. |
| `DELETE /api/v1/follow-ups/[id]` | none | `200 { ok: true }`. Dismisses, like `{ action: "dismiss" }`. |

Errors: `400 { error: "messageId is required" }` (POST without `messageId`), `400 { error: "Only sent messages can have a reminder" }` (received message or draft), `400 { error: "Unknown action" }`, `404 { error: "Message not found" }`, `404 { error: "Reminder not found" }` (not the caller's reminder).

## Templates

A template is an outbound message with status `template`, owned by the account.

| Method and path | Body | Response |
| --- | --- | --- |
| `GET /api/v1/templates` | none | `200 { templates: [{ id, subject, htmlBody, textBody }] }`, newest first, at most 200. |
| `POST /api/v1/templates` | `{ mailboxId, from, title, html?, text? }` | `201 { template: { id, subject, htmlBody, textBody } }`. `title` is trimmed to 200 characters; `html` or `text` must have content. `mailboxId` and `from` select the sender like a draft does. |
| `PATCH /api/v1/templates/[id]` | `{ title?, html?, text? }` | `200 { template }`. New in v1 (the web app has no edit route): omitted fields keep their value, and the result needs a title and content as on creation. |
| `DELETE /api/v1/templates/[id]` | none | `200 { ok: true }`. |

Errors: `400 { error: "Enter a title and content." }`, `403 { error: <reason> }` when the account may not send from that mailbox or the key may not use it, `404 { error: "Template not found" }` (also another account's template).

## Notes

Notes belong to the conversation of the message (every message of the thread resolves to the same notes).

| Method and path | Body | Response |
| --- | --- | --- |
| `GET /api/v1/messages/[messageId]/notes` | none | `200 { notes: [...] }`, oldest first. |
| `POST /api/v1/messages/[messageId]/notes` | `{ html, attachToMessage? }` | `201 { note }`. `attachToMessage: true` ties the note to this email instead of the whole conversation. `html` is trimmed, 1 to 40000 characters. |
| `PATCH /api/v1/messages/[messageId]/notes/[noteId]` | `{ html }` | `200 { note }`. Only the author. |
| `DELETE /api/v1/messages/[messageId]/notes/[noteId]` | none | `200 { ok: true }`. The author or a mailbox manager. |

Errors: `400 { error: "Note is empty" | "Note is too long" }`, `403 { error: "You cannot change this note" }`, `404 { error: "Note not found" }`.

## Unsubscribe

`POST /api/v1/messages/[messageId]/unsubscribe`, body `{ action?: "unsubscribe" | "unsubscribe_and_trash", previewOnly?: boolean }` (all optional).

- `200 { ok: true, method: "one-click" | "mailto", trashedCount? }`: the server unsubscribed.
- `200 { ok: true, method: "link", url, trashedCount? }`: the app opens `url` for the person to finish.
- `200 { ok: true, preview: { sender, count } }` with `previewOnly`: how many past messages from the sender `unsubscribe_and_trash` would move to Trash (starred and filed mail stay).
- The target is always derived from the stored message, never from the request. `unsubscribe_and_trash` and `previewOnly` need manage access to the mailbox (else 404).
- Errors: `404 { error: "This message does not offer a way to unsubscribe" }`, `409 { error: "This message can't be unsubscribed" }` (spam), `429 { error: "Too many unsubscribe attempts" }` (30 per minute per account).

## Sender details

| Method and path | Response |
| --- | --- |
| `GET /api/v1/messages/[messageId]/authentication` | `200` with `Cache-Control: private, no-store`: `{ available: true, ... }` with `spf`, `dkim`, `dmarc` (`{ status, detail }` or null), `signedBy`, `mailedBy`, `senderIp`, `encryption` and `aligned` of a received message, or `{ available: false, reason: "outbound" \| "not-retained" \| "unavailable" \| "untrusted" }`. Shape: `MessageAuthenticationResponse` (`src/lib/email/authentication-types.d.ts`). |
| `GET /api/v1/messages/[messageId]/bimi-logo` | `200` with `Content-Type: image/svg+xml`: the sender's BIMI logo (fetched by the server). `404` (empty body) when there is none: sent message, BIMI display switched off, the message did not pass DMARC, or the domain publishes no logo. Show it only inside an image view, never inline. |

## Open tracking

`GET /api/v1/messages/[messageId]/opens`: `200 { tracking: MessageTrackingSummary | null }` for a sent message, `{ tracking: null }` for a received one or when tracking was off. The web app shows this on sent messages (`src/components/messages/message-open-status.tsx`, `conversation-thread.tsx`), so the route exists.

## Save an attachment to Drive

`POST /api/v1/messages/[messageId]/attachments/[attachmentId]/save-to-drive`, no body. Needs both scopes: `mail:extras` and `drive`. The key gets `drive` only when the account has Drive on at sign-in, and the account's current `driveEnabled` is checked on every call.

- `200 { item }`: a Drive item at the root that points at the attachment's stored object (no copy). `200 { item, alreadySaved: true }` when it is already there; a trashed copy is restored.
- Errors: `403 { error: "Forbidden" }` without `mail:extras` or `drive`, `403 { error: "Drive is disabled for this account" }`, `404 { error: "Not found" }` (message or attachment not readable), `413 { error: "File is too large" | "Not enough Drive storage left for this file" }`.
- The web route also has `GET` (whether it is saved already); the native app does not get it in this package.

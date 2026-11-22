# Native API: mail extras (B3 part a)

Snooze, scheduled send and folder counts for the native apps. Every route is a thin wrapper: `authenticateNativeRequest(env, request, "mail:extras")` (see `docs/native-api.md`), then the same service function the web route calls. The logic lives in `src/lib/messages/extras.ts` (snooze, reschedule, cancel, send now), `src/lib/messages/list.ts` (the message list) and `src/lib/messages/counts.ts` (folder counts); the web routes call the same functions with no mailbox restriction.

## Common rules

- Scope `mail:extras` (a device key gets it when the app asks for it at sign-in). `POST /api/v1/send` is the one exception, see below.
- Errors from the auth helper: `401 { "error": "Unauthorized" }` without a valid key, `403 { "error": "Forbidden" }` for a key without the scope.
- A key restricted to mailboxes (`mailboxIds`) only reaches those mailboxes. A message in another mailbox is `404 { "error": "Message not found" }`, exactly as if the account had no access. Lists and counts only cover the allowed mailboxes (an empty list, never the account's other rows); naming another mailbox is `404 { "error": "Mailbox not found" }`.
- A message in a mailbox the account has no (or too little) access to is a 404, like on the web. Read-only access to a shared mailbox is enough to see a scheduled message but not to change it (403, below).
- Timestamps are ISO 8601 strings. `message id` is `messages.id`, the same value as the JMAP `Email.id`.
- Bodies are JSON. A body that is not JSON is a 400 on the routes that need one.

## Snooze

### `POST /api/v1/messages/{id}/snooze`

Body `{ "snoozedUntil": "2026-12-01T08:00:00.000Z" }`. Hides an inbox message until that time. Response `200 { "ok": true }`.

- `400 { "error": "Choose a future snooze time" }`: missing, invalid or past time (or a body that is not JSON).
- `404 { "error": "Message not found" }`: unknown id, not an inbound received message, no manage right on the mailbox, or outside the key's mailboxes.

Web equivalent: `POST /api/messages/{id}/snooze`.

### `DELETE /api/v1/messages/{id}/snooze`

No body. Clears the snooze. Response `200 { "ok": true }`. `404 { "error": "Message not found" }` as above.

### `GET /api/v1/messages?view=snoozed`

The currently snoozed inbox messages. Same list, paging and row shape as `GET /api/messages?snoozed=true`.

## Message lists

### `GET /api/v1/messages?view=snoozed|scheduled`

Without `view` this route keeps its old behaviour (scope `read`, API-key clients). With `view` it needs `mail:extras`. Other values of `view` are `400 { "error": "view must be snoozed or scheduled" }` (after the scope check).

Query: `mailboxId`, `limit` (max 100, default 50), `offset`, `group=thread`, `q`, `read`, `starred` as on `GET /api/messages`. Response `{ messages, total, limit, offset, grouped }`; each message is the web list row (no bodies, `snippet` instead), with `scheduledAt` (ISO) on scheduled rows. `view=scheduled` lists queued outbound messages whose send job waits for its time (`GET /api/messages?scheduled=true`).

### `GET /api/v1/scheduled`

Same as `GET /api/v1/messages?view=scheduled`. Response as above.

### `GET /api/v1/messages/counts`

Query `mailboxId` (optional). Response `{ "counts": { folders, customFolders, mailboxes } }`, identical to `GET /api/messages/counts`; `folders` includes `snoozed` and `scheduled` totals. `404 { "error": "Mailbox not found" }` for a mailbox the account cannot read or the key may not use.

## Scheduled send

### `POST /api/v1/send` with `scheduledAt`

The existing route (JSON body of `sendEmailSchema`: `from`, `to`, `cc`, `bcc`, `subject`, `text`, `html`, `mailboxId`, `inReplyTo`, `references`, `threadId`, `attachments[]` with `contentBase64`, `scheduledAt`, `undoSend`, `trackOpens`, `followUpDays`). Auth:

- Keys with scope `send` work as before and send immediately or, with `scheduledAt`, later.
- Keys with `mail:extras` but without `send` (native device keys) may only schedule: a body without `scheduledAt` is `403 { "error": "Forbidden" }`, and `scheduledAt` must lie in the future.
- Keys with neither scope get `401 { "error": "Unauthorized" }`, as before.

`scheduledAt` is an ISO 8601 datetime with offset (`2026-12-01T08:00:00Z`). Past times are `400 { "error": "Scheduled time has already passed" }`. The check is the web route's `isPastSchedule`, which tolerates 60 seconds of clock skew; for keys without `send` there is no tolerance. This check is new for `send` keys too: before, an old `scheduledAt` sent the message at once.

Response `200 { "messageId": "…", "scheduled": true, "scheduledAt": "…" }`. Other errors, unchanged: `400` invalid body (zod flatten) or limits, `403` no right to send from the mailbox or an address that does not belong to it (send_as and send_on_behalf are enforced in `sendEmail`; a send_on_behalf message is stored with the "<name> on behalf of <mailbox>" sender, as on the web), `404 { "error": "Mailbox not found" }` for a mailbox outside the key's mailboxes, `413` body too large, `429` daily limit. `mailboxId` is required.

Attachments are still sent as base64 in the body; JMAP blob ids are not accepted here (open point).

### `POST /api/v1/messages/{id}/reschedule`

Body `{ "scheduledAt": "2026-12-02T08:00:00.000Z" }`. Response `200 { "ok": true, "scheduledAt": "…" }`.

- `400 { "error": "Choose a future send time" }`: missing, invalid or past time.
- `404 { "error": "Message not found" }`: unknown id, no read access, or outside the key's mailboxes.
- `403 { "error": "You cannot schedule sends from this mailbox" }`: read-only access.
- `409 { "error": "This message is not scheduled" }`, or `"This message is already being sent"`.

Web equivalent: `POST /api/messages/{id}/reschedule`.

### `POST /api/v1/messages/{id}/cancel-schedule`

No body. Cancels the send and returns the message to Drafts. Response `200 { "ok": true }`. Errors as above with `403 { "error": "You cannot cancel sends from this mailbox" }`.

### `POST /api/v1/messages/{id}/send-now`

No body. Sends a queued message at once. Response `200 { "ok": true }`. Errors: `404`, `403 { "error": "You cannot send from this mailbox" }`, `409 { "error": "This message is already on its way" }`, `500 { "error": "<delivery error>" }` when delivery fails.

## Tests

`tests/native-b3a.test.mjs` runs the web and `/api/v1` handlers against an in-memory SQLite database and compares them (snooze, reschedule, lists, counts), and covers 401/403, foreign mailboxes, restricted keys and scheduled sending. Delivery itself (`send-now` success, immediate send) needs the provider chain and is not run there.

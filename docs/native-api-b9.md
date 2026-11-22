# Native app API: administration, system (B9)

Routes under `/api/v1/admin/system/**`, scope `admin:system`. Only the primary administrator can hold that scope. Every route is a thin wrapper: `authenticateNativeRequest(env, request, "admin:system")` (device key plus `X-Tarle-Admin-Token`, see `docs/native-api-b2.md`), the same `isPrimaryAdmin` check the web route makes, then the handler the web session route calls. The shared handlers live in `src/lib/admin-system/*.ts`; the web routes under `/api/admin/{general,providers,usage,ai-usage}`, `/api/{audit-logs,activity,webhooks,backups}` call them too, so validation, limits and stored results cannot drift.

Differences from the web routes:

- Auth is the Bearer device key plus the admin token. Session cookies and the session `Origin` check do not apply.
- No key `401`; a key without a live admin token for `admin:system` (or an admin who is not the primary administrator) `403`, `{ "error": "Admin token required" }` or `{ "error": "Invalid admin token" }`.
- A malformed JSON body is `400` (`PATCH /api/webhooks/[id]` failed with `500` before; the web route answers `400` now as well).
- Responses that carry a webhook signing secret (create, rotate) are `Cache-Control: no-store`, on web and native.

## Routes

| Route | Same as web | Notes |
| --- | --- | --- |
| `GET`, `PUT /api/v1/admin/system/general` | `/api/admin/general` | `{ outboundAttachmentMaxMb, driveStorageLimitGb, defaultMailboxStorageLimitGb, defaultMailboxDailySendLimit }`; `PUT` takes any subset, `null` removes a limit, invalid or empty body `400` |
| `GET /api/v1/admin/system/providers` | `GET /api/admin/providers` | `{ providers: [{ provider, configured, summary, limit: { daily, monthly }, usage: { today, month } }] }`. `summary` is the masked one (SES region and key hint, SMTP and Mailjet summary); never a secret |
| `PUT /api/v1/admin/system/providers/[provider]` | `PUT /api/admin/providers/[provider]`, limit part only | body `{ limit: { daily: int > 0 \| null, monthly: int > 0 \| null } }`, answers `{ status }`. A body with `credentials` (or any other key) is `400` and nothing is stored; an unknown provider `404`. Saving, re-checking and clearing credentials stay web only |
| `GET`, `PUT /api/v1/admin/system/usage` | `/api/admin/usage` | `PUT { billingDay: 1..28 }`; `GET` uses the account's time zone (or `?timeZone=`, `X-Time-Zone`) |
| `GET /api/v1/admin/system/ai-usage?page=` | `GET /api/admin/ai-usage` | 20 rows per page, totals and the last 30 days; bad `page` `400` |
| `GET /api/v1/admin/system/audit-logs?limit=&offset=` | `GET /api/audit-logs` | sign-in and sign-out entries, newest first. `limit` defaults to 100 and is at most 200, `offset` pages (default 0). Same two parameters on the web route |
| `GET /api/v1/admin/system/activity?limit=&offset=` | `GET /api/activity` | as above, without target and mailbox columns |
| `GET`, `POST /api/v1/admin/system/webhooks` | `/api/webhooks` | list with delivery stats; create `{ url (public https), events, description?, maxAttempts? }` answers `{ id, url, secret, events }`, the secret exactly once |
| `GET`, `PATCH`, `DELETE /api/v1/admin/system/webhooks/[id]` | `/api/webhooks/[id]` | `PATCH` takes `url`, `description`, `events`, `enabled`, `maxAttempts`, `rotateSecret: true` (answers `{ ok, secret }` with the new secret once); no change `400`; another account's or unknown id `404` |
| `POST /api/v1/admin/system/webhooks/[id]/test` | `/api/webhooks/[id]/test` | sends a synthetic event, answers `{ deliveryId, status }` |
| `GET /api/v1/admin/system/webhooks/[id]/deliveries?limit=&status=` | `/api/webhooks/[id]/deliveries` | at most 100, payload preview 2000 characters |
| `POST /api/v1/admin/system/webhooks/[id]/deliveries/[deliveryId]/retry` | same path under `/api/webhooks` | answers `{ status }`, unknown delivery `404` |
| `GET`, `POST /api/v1/admin/system/backups` | `/api/backups` | `GET` gives `{ settings, backups, configuration }` (latest 100); `POST` runs a manual backup, answers `{ backupId }` or `400 { error }` |
| `DELETE /api/v1/admin/system/backups/[id]` | `DELETE /api/backups/[id]` | `404` unknown, `409` while the backup is queued or running (the web route answered `403` for this) |
| `GET /api/v1/admin/system/branding` | `GET /api/branding` | `{ appName, hasCustomIcon, canCustomizeBranding }` |

## Not in B9 (web only)

Backup restore and download, backup settings, provider credentials (Resend key, AWS, Brevo, Mailjet, SMTP), branding changes, and the other admin pages. There is no route for them under `/api/v1/admin/system`: a request answers `404`, a wrong method on an existing path `405`.

## Tests

`tests/native-b9.test.mjs` runs the routes and their web twins against in-memory SQLite with the real admin-session sign-in: `401` without key, `403` without admin token and for a delegated (non-primary) admin, parity for general `GET` and `PUT` (stored values and refusals), provider caps and credential rejection, billing day, AI usage paging, audit and activity paging with the 200 cap, webhook create, rotate, update, delete, deliveries, backup list, create and delete, and the absence of restore and download.

# Native app API: Drive (B6)

Routes under `/api/v1/drive/**`. Every route is a thin wrapper: `authorizeNativeDrive` (`src/lib/drive/auth.ts`), then the same handler the web session route calls. The shared handlers live in `src/lib/drive/handlers.ts`; the web routes under `/api/drive/*` call them too, so validation, limits, owner-only rules and stored results cannot drift.

`authorizeNativeDrive` is `authenticateNativeRequest(env, request, "drive")` (see `docs/native-api.md`) plus the Drive gate of the web routes (`driveAccessError`):

- `401 { error: "Unauthorized" }`: no, unknown or revoked key, disabled or deleted account.
- `403 { error: "Forbidden" }`: the key has no `drive` scope. Device login only grants it when the account has Drive on, and the scope is fixed at login.
- `403 { error: "Drive is disabled for this account" }`: the key has the scope but an admin has switched Drive off since. Checked on every request, so it takes effect at once.
- No session `Origin` check: that protects cookie sessions only.
- A malformed JSON body is treated as an empty one, as on the web (the usual `400` of the route follows).

Same as web in everything else: names are normalised (`normalizeDriveName`), `404` hides items the user cannot reach, owner-only actions answer as listed below. Errors are `{ error }`.

## Routes

| Route | Same as web | Notes |
| --- | --- | --- |
| `GET /api/v1/drive/items?view=&parent=&q=&types=` | `GET /api/drive/items` | `view`: `my` (default), `shared`, `trash`, `attachments`. `parent` lists a folder (own or shared), `q` searches My Drive by name (200 rows), `types` filters by category (`parseDriveCategories`). Answer: `{ items, path, role, storageUsed, storageLimit }`; `storageLimit` is `null` without a limit. `trash` lists the owner's trashed items and trashed email attachments. |
| `POST /api/v1/drive/items` | `POST /api/drive/items` | Creates a folder: `{ name, parentId? }`. In a shared folder the owner is the folder's owner (needs edit). `{ item }`. |
| `GET /api/v1/drive/folders` | `GET /api/drive/folders` | `{ folders: [{ id, name, parentId }] }`, the user's own, flat, not trashed. |
| `PATCH /api/v1/drive/items/[id]` | `PATCH /api/drive/items/[id]` | `{ name?, trashed? }`, at least one of them (an empty or unreadable body is `400`). Rename and trash need edit; restore (`trashed: false`) is owner only (`403` for an editor). `{ item }`. |
| `DELETE /api/v1/drive/items/[id]` | `DELETE /api/drive/items/[id]` | Deletes forever; owner only (`404` for anyone else), and only from the trash (`409` otherwise). |
| `POST /api/v1/drive/items/bulk` | `POST /api/drive/items/bulk` | `{ action: "trash" | "restore" | "move" | "delete", ids, parentId? }`, 1 to 200 ids. `trash` is allowed for editors, everything else is owner only (`403`). `delete` only removes items already in the trash. Answer `{ count }`. A folder cannot move into itself (`400`). |
| `POST /api/v1/drive/upload` | `POST /api/drive/upload` | See Upload. |
| `PUT`, `POST`, `DELETE /api/v1/drive/upload/[id]` | `/api/drive/upload/[id]` | Part, complete, abort. |
| `GET /api/v1/drive/items/[id]/content` | `GET /api/drive/items/[id]/content` | See Download. |
| `GET`, `POST`, `DELETE /api/v1/drive/items/[id]/shares` | `/api/drive/items/[id]/shares` | Owner only (`404` for anyone else, also for editors and for trashed items). `GET` gives `{ shares: [{ id, userId, name, email, role }], linkToken }`; `POST { email, role: "view" | "edit" }` (default `view`; unknown account `404`, yourself `400`); `DELETE ?shareId=`. `POST` and `DELETE` answer `{ shares }`. |
| `POST /api/v1/drive/items/[id]/link` | `POST /api/drive/items/[id]/link` | `{ enabled: boolean }` answers `{ linkToken }`; a body without a boolean `enabled` (empty or unreadable) is `400` and changes nothing. Owner only. Turning it on again keeps the token; turning it off clears it, so the old link dies. The public URL is the web app's (`/api/drive/public/<token>`, unauthenticated). |
| `POST /api/v1/drive/attachments` | `POST /api/drive/attachments` | `{ action: "trash" | "restore" | "delete", ids }` on email attachments (by attachment id), 1 to 200. Needs more than read-only access to the mailbox. `delete` only removes trashed ones. Answer `{ count, denied }`; `403` when everything was denied. |
| `GET /api/v1/drive/attachments/[id]/content` | `GET /api/drive/attachments/[id]/content` | An email attachment, same streaming rules as the file download. `404` for a trashed one. |

Items are `DriveItemDto` (`src/lib/drive/types.d.ts`): `id`, `kind`, `name`, `size`, `contentType`, `parentId`, `ownerId`, `ownerName`, `ownerHasAvatar`, `role` (`owner`, `edit`, `view`), `shared`, `linkToken` (only for the owner), `trashedAt`, `updatedAt`, and `source` for email attachments (`{ messageId, subject, direction, canDelete }`). An attachment's `id` is the attachment id; it is read through the `attachments/[id]/content` route.

## Upload

1. `POST /api/v1/drive/upload` with `{ name, size, contentType?, parentId?, fingerprint? }` (`size` is an integer, bytes). Answer `{ id, partSize, parts, uploaded: [] }`. The part size is 64 MiB (`DRIVE_PART_BYTES`), 10,000 parts at most, so a file is at most 640 GiB. A larger `size` is `413`; so is a file that does not fit into what is left of the quota (`{ error: "Not enough Drive storage left for this file" }`, quota = `storageLimit`, counting open uploads). An empty file is stored at once and answers `{ item, complete: true }`.
2. `PUT /api/v1/drive/upload/[id]?part=N` (N from 1 to `parts`) with the raw bytes of the part as the body (no multipart form) and a `Content-Length` header. Every part but the last must be exactly `partSize` bytes, the last one `size - (parts - 1) * partSize`; anything else is `400`. Re-sending a part replaces it. Answer `{ partNumber, etag }`.
3. `POST /api/v1/drive/upload/[id]` completes the upload (`409` while parts are missing) and answers `{ item }`; only then is the file listed.
4. `DELETE /api/v1/drive/upload/[id]` aborts and discards the parts.

Resume: send the init request again with the same `name`, `size`, `parentId` and `fingerprint` (any stable string for the file, max 100 characters; the app picks it, for example size plus modification date plus a hash of the first block). The server answers the open upload with `resumed: true` and `uploaded: [1, 2, …]`, the parts it already has; the app continues with the missing ones. Open uploads are dropped after 3 days without activity. Another user cannot reach someone else's upload (`404`).

Uploads into a shared folder need edit; the file then belongs to the folder's owner, and so does the quota.

## Download

`GET /api/v1/drive/items/[id]/content` (and the attachment route) streams the file:

- `ETag` (`"<id>-<updated>-<size>"`, changes when the file changes) and `Accept-Ranges: bytes`.
- `Range: bytes=a-b`, `bytes=a-` or `bytes=-n` answers `206` with `Content-Range`; an unsatisfiable range is `416` with `Content-Range: bytes */<size>`. A multi-range request is served whole. `If-Range` with another ETag serves the whole file.
- `?download=1` always sends `application/octet-stream` as an attachment. Without it only safe types (images, PDF, text and similar) get their own content type; HTML, SVG and anything unknown is opaque bytes.
- `Cache-Control: private, no-store`, `X-Content-Type-Options: nosniff`, a restrictive `Content-Security-Policy`.
- `404` for an item the user cannot reach, `400` for a folder.

## Mailbox restricted keys

Drive items are per account, not per mailbox, so a key limited to mailboxes keeps full access to its Drive. Email attachments are the exception: `view=attachments`, the trash view's attachments, the attachment action route and the attachment download only reach attachments of the key's mailboxes. A message without a mailbox is outside any restriction, and an attachment outside answers like a missing one (`404`, and `denied` in the action route).

## Differences to the web routes

- Auth and the missing Origin check, as above.
- One internal change for both: `listDriveAttachments` takes the key's mailbox list (web passes none).
- The web routes behave as before; the handler code moved to `src/lib/drive/handlers.ts` unchanged.

## Tests

`tests/native-b6.test.mjs` runs the routes against in-memory SQLite and a directory-backed bucket (`server/runtime/file-bucket.ts`, multipart uploads included): 401 on every route, 403 without the scope and with Drive off, web and v1 parity for list, create, rename and trash, owner-only share, link and delete forever, bulk actions, upload in several parts with resume by fingerprint and abort, quota and size `413`, `Range`, `If-Range` and `ETag`, public link toggle, email attachments and a mailbox restricted key.

Part size in tests: `DRIVE_PART_BYTES` is a constant, there is no override. The multi-part tests with small files lower the stored `drive_items.upload_part_size` after init (the server reads the size from the row, so it behaves as an upload that was started with that part size). One test, "200 MiB in 64 MiB parts", uses the real size: the parts are streamed to the bucket in 1 MiB chunks, so memory stays small (about 200 MiB of temporary disk space), and the download is hashed while streaming.

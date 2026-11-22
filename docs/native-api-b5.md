# Native app API: contacts (B5)

Routes under `/api/v1/contacts/**`, scope `contacts` (every device key can carry it, see `docs/native-api.md`). Every route is a thin wrapper: `authenticateNativeRequest`, then the same handler the web session route calls. The shared handlers live in `src/lib/contacts/handlers.ts`; `/api/contacts`, `/api/contacts/block` and `GET /api/contacts/avatar` call them too, so validation, limits and stored results cannot drift.

Differences from the web routes:

- Auth is the Bearer or Basic device key. Web session cookies do not apply. No or an invalid key is `401`, a key without `contacts` is `403 { "error": "Forbidden" }`.
- A malformed JSON body is `400` (the web routes answer the same way now; before, they failed with `500`).
- Contacts belong to the mailbox owner and are addressed through a `mailboxId` plus the contact's `address`, exactly like the web (there is no contact id in the URL). The mailbox decides access: reading needs read access, every change needs manage access, anything else is `404 { "error": "Mailbox not found" }`. A key limited to mailboxes gets the same `404` for a mailbox outside its list.

| Route | Same as web | Notes |
| --- | --- | --- |
| `GET /api/v1/contacts?mailboxId=&q=&limit=` | `GET /api/contacts` | listing, alphabetical, substring match on name or address, `limit` default 200, max 500. Answer `{ contacts: [...] }` |
| `GET /api/v1/contacts?mailboxId=&address=` | `GET /api/contacts?address=` | one contact; an unknown address gives an empty card (`source: null`). Answer `{ contact }` |
| `POST /api/v1/contacts` | `POST /api/contacts` | `{ mailboxId, address, displayName? }`, name at most 100 characters. Creates or renames a manual contact, looks up a Gravatar for a new one. Answer `{ contact }` |
| `PATCH /api/v1/contacts` | `PATCH /api/contacts` | `{ mailboxId, address, displayName }`, name required. The name of the user's own account address can only be changed by that user (`403` otherwise) |
| `DELETE /api/v1/contacts?mailboxId=&address=` | `DELETE /api/contacts` | removes the contact and its stored avatar. `{ ok: true }` |
| `GET /api/v1/contacts/search?mailboxId=&q=&limit=` | new, for recipient autocomplete | see below |
| `POST /api/v1/contacts/block` | `POST /api/contacts/block` | `{ mailboxId, address }`; marks the contact blocked and adds the mailbox's trash rule. `{ contact: { email, blocked: true } }` |
| `DELETE /api/v1/contacts/block?mailboxId=&address=` | new (no web unblock yet) | see below |
| `GET /api/v1/contacts/avatar?mailboxId=&address=` | `GET /api/contacts/avatar` | image bytes with the web caching headers; `?variant=preview` for the small one; `404` without an avatar. Upload and delete stay web only |

A contact is `{ id, userId, email, displayName, source: "manual" | "inbound" | "outbound", blocked, remoteContentAllowed, lastSeenAt, createdAt, hasAvatar }`. The storage key of the avatar is never sent.

## Search

`GET /api/v1/contacts/search?mailboxId=&q=&limit=20` answers `{ contacts: [...] }` in the shape of the listing, alphabetical by name (address for nameless contacts). A contact matches when its address or its name starts with `q`, or any word of its name does ("smi" finds "Dana Smith"). Case-insensitive, `%` and `_` in `q` are literal, an empty `q` lists the first contacts. `limit` defaults to 20 and is capped at 50. `mailboxId` is required (`400` without), because the contacts are the mailbox owner's. Blocked contacts are returned with `blocked: true`; the app hides them from suggestions, like the web composer does.

The query narrows to one owner through `contacts_user_idx` and tests the prefix on those rows. On in-memory SQLite with 5 000 contacts it takes 1 to 3 ms (`tests/native-b5.test.mjs` asserts under 300 ms); no extra index or migration was needed.

## Block and unblock

`POST` blocks an address for a mailbox: the contact is flagged `blocked` (created when unknown) and the rule `block:<mailboxId>:<address>` sends mail from it to the trash. `DELETE` removes that rule and clears the flag once no other `block:` rule for the address is left on the owner's mailboxes, so unblocking one of two mailboxes keeps the contact blocked. Answer `{ contact }`. Rules a user made by hand in Settings are not touched; remove those through `/api/v1/settings/routing-rules`.

## Tests

`tests/native-b5.test.mjs` runs the routes against in-memory SQLite: create, update, read, list and delete stored and answered identically by web and v1, validation errors, `401` and `403` on every route, another user's contacts neither visible nor editable, mailbox-restricted keys, search prefix and limit rules, the 5 000 contact timing, block and unblock, the avatar.

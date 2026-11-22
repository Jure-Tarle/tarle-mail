# Native app API

Notes for the `/api/v1` routes the native macOS and iOS apps call.

## Authentication helper

`authenticateNativeRequest(env, request, scope, verifyAdminToken?)` in `src/lib/api/native-auth.ts` authenticates a request with a Bearer or Basic API key (through `authenticateApiRequest`) and returns `{ user, key, mailboxIds }`, or a JSON error response to return as is:

- `401 { error: "Unauthorized" }`: no key, unknown or revoked key, or the account is disabled or deleted.
- `403 { error: "Forbidden" }`: the key lacks the scope, or an `admin:*` scope is used by a non-admin account.
- `403 { error: "Admin token required" | "Invalid admin token" }`: an `admin:*` scope without a valid `X-Tarle-Admin-Token` header. Until the admin token store exists the default verifier rejects every token, so `admin:*` routes stay closed.

`mailboxIds` is the key's mailbox restriction (`null` when the key has none). Routes must apply it to every mailbox, message and folder lookup. The scopes are listed in `NATIVE_SCOPES` (`src/lib/api/scopes.ts`).

API keys have no "disabled" flag: revoking a key deletes its row, and the next request fails with 401. The helper does not filter by key kind (`legacy`, `mcp`, `device`), so any key with the scope passes.

## IDs

JMAP Email ids and the REST message ids are the same value: the `messages.id` column. No mapping function is needed.

- JMAP `Email.id` is `row.id` (`src/lib/jmap/email-objects.ts:110`); `Email/get` looks rows up with `inArray(messages.id, ...)` (`src/lib/jmap/emails.ts:90`), and `Email/set` update and destroy use `eq(messages.id, id)` (`src/lib/jmap/emails.ts:318`, `:338`).
- The REST route `GET /api/messages/[messageId]` passes the path segment to `getMessageWithBodyForUser`, which selects `eq(messages.id, messageId)` (`src/app/api/messages/[messageId]/route.ts:15`, `src/lib/email/inbound.ts:340`).
- The JMAP `blobId` is different: `messageBlobId(id)` is `msg~<messageId>` (`src/lib/jmap/ids.ts:30-32`, used at `src/lib/jmap/email-objects.ts:111`). Strip the `msg~` prefix with `decodeBlobId` (`src/lib/jmap/ids.ts:37`) to get the message id.
- JMAP thread ids are `threadId ?? id` (`src/lib/jmap/email-objects.ts:36-38`), so a message without a thread is its own thread.
- JMAP Mailbox ids are not REST ids: they encode `mailboxId`, `mailboxId~<role>` or `mailboxId~f~<folderId>` (`src/lib/jmap/ids.ts:11-23`). A `mailboxIds` restriction from the key holds plain mailbox ids, the first segment of those.

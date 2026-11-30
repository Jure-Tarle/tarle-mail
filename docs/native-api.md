# Native app API

Notes for the `/api/v1` routes the native macOS and iOS apps call.

## Authentication helper

`authenticateNativeRequest(env, request, scope, verifyAdminToken?)` (`scope` is a `NativeScope` or plain `jmap`) in `src/lib/api/native-auth.ts` authenticates a request with a Bearer or Basic API key (through `authenticateApiRequest`) and returns `{ user, key, mailboxIds }`, or a JSON error response to return as is:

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

## Device login and scopes

`POST /api/auth/device` (`src/app/api/auth/device/route.ts`) signs an app in with the account password and answers with a device key. Both request forms take an optional `scopes: string[]` (max 20 entries):

- First step: `{ email, password, deviceName, scopes? }`.
- Second step after MFA (`{ mfaRequired, challengeToken }`): `{ challengeToken, code, deviceName, scopes? }`. The login challenge does not store scopes, so the app sends them again; the same rules apply, so a changed list cannot gain anything the first list could not.

Granted scopes are `["jmap"]`, plus the requested ones from `mail:extras`, `settings`, `contacts`, plus `drive` if requested and the account has Drive on (`users.driveEnabled`). Everything else is dropped without an error: unknown strings, `admin:*` (also for admins) and the legacy admin API scopes. Without `scopes` the key gets exactly `["jmap"]`, as before. The response is `{ ok, key, keyId, email, scopes, sessionUrl }`, where `scopes` is what was granted (store it; the app can also read it from `/api/v1/me`). Scopes are fixed when the key is issued: a later change of Drive access or role does not alter an existing key, and a key without `drive` needs a new sign-in to get it. `grantDeviceScopes` in `src/lib/auth/device-keys.ts` holds the rule, which keeps the "device keys never carry admin scopes" invariant. Settings > Devices in the web app lists each device's scopes.

## GET /api/v1/me

`src/app/api/v1/me/route.ts`, scope `jmap`, header `Cache-Control: no-store`. The account is read on every call, so a role change shows on the next request. Errors: `401` without a valid key, `403` for a key without `jmap`.

```json
{
  "id": "…", "email": "…", "name": "…",
  "role": "admin | user",
  "isPrimaryAdmin": false, "canManageUsers": false, "canManageDomains": false,
  "driveEnabled": true, "requireSecondFactor": false, "totpEnabled": false,
  "timeZone": "Europe/Berlin | null",
  "scopes": ["jmap", "settings"],
  "keyKind": "device | legacy | mcp",
  "attachmentPolicy": { "maxMb": 25, "cloudThresholdBytes": 3000000 },
  "mailboxes": [{ "id": "…", "address": "name@host", "displayName": "… | null", "type": "personal | shared", "permission": "read_only | send_on_behalf | send_as | full_access", "isPrimary": true }]
}
```

- `isPrimaryAdmin`, `canManageUsers` and `canManageDomains` are the effective values (`src/lib/auth/admin.ts`): true for the primary admin, and for an admin the primary granted the capability. They are never true for a `user` role, whatever the stored column says.
- `attachmentPolicy` is the same data as `GET /api/attachment-policy`.
- `mailboxes` are the mailboxes the account owns or has been given access to (`listAccessibleMailboxes`). When the key is restricted to mailboxes (`mailboxIds`), only those are listed.

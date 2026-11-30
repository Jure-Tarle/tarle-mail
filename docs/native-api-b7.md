# Native app API: administration of accounts, mailboxes and sharing (B7)

Routes under `/api/v1/admin/accounts/**` and `/api/v1/admin/mailboxes/**`. Every route is a thin wrapper: `authenticateNativeAdmin` (`src/lib/admin/native-admin.ts`), then the same handler the web session route calls. The shared handlers live in `src/lib/admin/accounts.ts` and `src/lib/admin/mailboxes.ts` (plus `updateMailboxSettings` in `src/lib/settings/mailbox-settings.ts`); the web routes under `/api/accounts/**` and `/api/mailboxes/**` call them too, so permissions, validation, limits, audit entries and stored results cannot drift. The existing `/api/v1/accounts` and `/api/v1/mailboxes` routes for admin API keys are unchanged.

## Authentication

- Bearer or Basic **device key** (`ep_...`) plus the header `X-Tarle-Admin-Token` from `POST /api/v1/me/admin-session` (`docs/native-api-b2.md`). The check is `authenticateNativeRequest(env, request, "admin:users")`: no key `401`, no or invalid token `403`, a key that is not a device key or an account that is not an admin `403`.
- The user is read fresh on every request, so a demotion (`role`, `canManageUsers`) answers `403` on the next call.
- A key limited to mailboxes (`mailboxScopeEnabled`) cannot administer: `403`.
- Then the **same licence gate** as the matching web route: accounts and sharing routes need a licence that allows account management (and, for sharing and ownership, Team sharing); the mailbox create/patch/delete, alias and storage routes have no gate on the web and none here.
- The permission helpers are the web ones: `canManageUsers`, `isPrimaryAdmin`, `canManageUserAccount`, `getMailboxSettingsAccess` (`canManage`), the shared-mailbox owner rule. A delegated admin (`canManageUsers`, not primary) cannot create admins, change roles, or touch admin accounts; domain and user-management rights of an account only change through the primary admin (the fields are ignored otherwise, as on the web).
- Differences from the web routes: no session cookie or `Origin` check; a malformed JSON body is `400` (some web routes failed with `500` before); a step-up proof is a grant bound to the device key, never the password in the body.

## Accounts (`admin:users`)

| Route | Same as web | Notes |
| --- | --- | --- |
| `GET /api/v1/admin/accounts` | `GET /api/accounts` | `{ accounts, seats: { limit, used } }`; each account also has `storageUsedBytes` (mail plus Drive bytes, as on the usage page; one aggregate query, `0` when empty). There is no per-account limit |
| `POST /api/v1/admin/accounts` | `POST /api/accounts` | `{ username, domainId, password, role?, useAllDomains?, aliases? }`. `403` without `canManageUsers`, and for `role: "admin"` unless primary. `201 { account }`; `409` if the address is taken |
| `GET /api/v1/admin/accounts/[id]` | `GET /api/accounts/[id]` | adds `editable`, `canChangeRole`, `canTransferPrimary`, `passwordSet`, `canForwardEmail` |
| `PATCH /api/v1/admin/accounts/[id]` | `PATCH /api/accounts/[id]` | `{ name, role, disabled, canManageMailboxes, canManageDomains?, canManageUsers?, calendarEnabled?, driveEnabled?, forwardingEmail?, password?, stepUpToken? }`; `403` for admin targets and role changes unless primary; `409` for a deleted account; the primary admin stays an enabled admin |
| `POST /api/v1/admin/accounts/[id]/recovery` | `POST /api/accounts/[id]/recovery` | body `{ stepUpToken }`; `200 { ok, link, expiresInMinutes: 30 }`, `Cache-Control: no-store` |
| `GET /api/v1/admin/accounts/[id]/mailboxes` | `GET /api/accounts/[id]/mailboxes` | `{ mailboxes: [{ id, localPart, displayName, domainId, hostname, type, storageUsedBytes, storageLimitBytes, dailySendLimit }] }` (`type` is `personal` or `shared`; the two limits are the effective ones, the mailbox's own value or else the admin default, `null` = unlimited; used bytes come from one grouped query, unmeasured messages count as 0); the admin's own account, or one they may manage (`canManageUserAccount`: a delegated admin sees plain users, not admins); otherwise `404` |
| `DELETE /api/v1/admin/accounts` | `DELETE /api/accounts` | `{ ids: string[], transferToId?: string }`: soft delete, drive and calendar go to `transferToId`. Not yourself (`400`), not the primary admin (`403`), not twice (`409`) |
| `POST /api/v1/admin/accounts/[id]/restore` | `POST /api/accounts/[id]/restore` | `409` if the account is not deleted |

Not included: transfer of the primary admin role (web only, irreversible), TOTP reset of another user (does not exist on the web either), avatars.

### Password reset and recovery link: step-up

1. `POST /api/v1/me/step-up` with `{ password, code?, action: "admin.password_reset" | "admin.recovery_link", targetUserId: <account id> }` (device key and admin token) returns `{ stepUpToken }`, valid 10 minutes, single use.
2. `PATCH .../accounts/[id]` with `password` and `stepUpToken`, or `POST .../accounts/[id]/recovery` with `stepUpToken`, spends it through `consumeStepUpGrant(env, { token, userId, keyId, action, targetUserId })`.

Without a token, with a made-up one, a wrong action, another target account, a grant of another device key or of a browser session, or an expired or used grant: `401 { error, code: "verification_required" }` and nothing changes. A passkey-only target is `409 passkey_only_password` (use the recovery link). On success the password changes, every session and device key of the target is revoked and the audit entry `auth.admin_password_reset` (actor, target, IP) is written; the recovery link writes `auth.admin_recovery_created`.

## Mailboxes (`admin:users`)

| Route | Same as web | Notes |
| --- | --- | --- |
| `POST /api/v1/admin/mailboxes` | `POST /api/mailboxes` | `{ domainId, localPart, displayName?, type?: "personal" \| "shared", ownerUserId? }`; shared needs the Team licence; `ownerUserId` must be an account this admin created. `409` if the address is a mailbox or alias |
| `GET /api/v1/admin/mailboxes/[id]` | `GET /api/mailboxes/[id]` | the mailbox with `permission`, `isPrimary`, `canManageSharing`; `404` without read access (own, shared grant, or a plain user's for `canManageUsers`) |
| `PATCH /api/v1/admin/mailboxes/[id]` | `PATCH /api/mailboxes/[id]` | `displayName`, `signature`, auto-reply fields, `useAllDomains`, and the admin limits `storageLimitGb` (`null` = default, `0` = unlimited) and `dailySendLimit`; limits need the admin role; answers `404` without manage access |
| `DELETE /api/v1/admin/mailboxes/[id]` | `DELETE /api/mailboxes/[id]` | owner with `canManageMailboxes`, or an admin for mailboxes of accounts they created; removes the routing first (`502` if that fails) |
| `GET`, `POST /api/v1/admin/mailboxes/[id]/ownership` | `/api/mailboxes/[id]/ownership` | `POST { type: "shared" }` or `{ type: "personal", ownerUserId }`. The primary mailbox of an account is `409`. Writes `mailbox.ownership_changed` |
| `GET`, `POST`, `DELETE /api/v1/admin/mailboxes/[id]/access` | `/api/mailboxes/[id]/access` | shared mailboxes the admin owns. `POST { userId, permission }` with `read_only`, `send_on_behalf`, `send_as` or `full_access` (an existing grant is updated); `DELETE ?userId=`. Like the web, grants and removals write no audit entry |
| `GET`, `POST`, `DELETE /api/v1/admin/mailboxes/[id]/aliases` | `/api/mailboxes/[id]/aliases` | `POST { domainId, localPart }`, `DELETE ?aliasId=`; both answer the full alias list. `POST` `409` for a taken address, `404` for a domain the mailbox owner does not own |
| `GET /api/v1/admin/mailboxes/[id]/storage` | `GET /api/mailboxes/[id]/storage` | `?detail=1` adds usage figures; `Cache-Control: no-store` |

## Tests

`node --test tests/native-b7.test.mjs` runs the routes against SQLite with the real admin token, step-up grants and web routes: parity of create account, patch, sharing and aliases against the web routes, `401` and `403` on every route, delegated admins, step-up rejections, session revocation, audit entries, and demotion on the next request.

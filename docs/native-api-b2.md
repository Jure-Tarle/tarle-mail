# Native app API: admin token and step-up (B2)

Native admin access never rides on the long-lived device key. The key keeps its non-admin scopes (`device-keys.ts`); `admin:users`, `admin:domains` and `admin:system` come from a short-lived **admin token** that needs the password and a second factor, and that is bound to one device key.

## Routes

### `POST /api/v1/me/admin-session`

Scope `jmap`, device key (`Authorization: Bearer ep_...`). Body `{ "password": string, "code": string }`; `code` is a TOTP code or an unused recovery code. The code is required even when the account's `requireSecondFactor` is off.

`200 { adminToken, scopes, expiresAt }` (`Cache-Control: no-store`). `expiresAt` is ISO 8601, 12 hours ahead. `scopes` are the ones the role has now: `admin:users` with `canManageUsers`, `admin:domains` with `canManageDomains`, `admin:system` for the primary admin. A new sign-in on the same key revokes that key's previous token.

| Status | `error` | When |
| --- | --- | --- |
| 400 | `invalid_request` | body does not parse |
| 400 | `password_incorrect` | wrong password (same as `POST /api/auth/step-up`) |
| 401 | `verification_required` | no `code` |
| 401 | `code_mismatch` | wrong TOTP or recovery code |
| 401 | `Unauthorized` | unknown or revoked key, disabled account |
| 403 | `device_key_required` | key is an app password or API key, not a device key |
| 403 | `admin_required` | account is not an admin |
| 403 | `passkey_only` | account has no password; use the web administration |
| 403 | `totp_required` | admin has no TOTP; no native admin access until it is set up in the web app |
| 403 | `no_admin_scopes` | admin without user, domain or system rights |
| 429 | `rate_limited` | login rate limit (`allowLoginAttempt`), `Retry-After: 60` |

Writes an `auth.admin_session` audit entry.

### `DELETE /api/v1/me/admin-session`

Scope `jmap`. With `X-Tarle-Admin-Token` it revokes that token; without it, every live token of the calling key. Always `200 { ok: true }` for a valid key. Writes `auth.admin_session_revoked`.

### `POST /api/v1/me/step-up`

Needs the device key, `X-Tarle-Admin-Token` and scope `admin:users`. Body is exactly `passkeyStepUpSchema`: `{ password, code?, action, targetUserId? }`. Only `admin.password_reset` and `admin.recovery_link` are allowed natively; any other action is `400 invalid_request`. Checks as in `src/app/api/auth/step-up/route.ts`: password always, code when `requireSecondFactor`. Same error shape as above (`400 password_incorrect`, `401 verification_required`, `401 code_mismatch`, `409 verification_required` when the security state moved while issuing, `429 rate_limited`).

`200 { stepUpToken }`, valid 10 minutes, single use.

## Admin token rules

Checked on every `admin:*` request by `authenticateNativeRequest` through `verifyNativeAdminToken` (`src/lib/api/native-admin-token.ts`). All must hold:

- the key is a `device` key and the account is an enabled `admin`
- header `X-Tarle-Admin-Token` hashes to a stored token (SHA-256; the token itself is never stored), not revoked, not expired
- the token belongs to this key and this user and lists the requested scope
- `securityVersion` equals the one stored at issue (password change, second-factor or passkey change bump it)
- the role still entitles the user to the scope (a demotion or a removed right works on the next request)

Deleting the device key deletes its tokens (`ON DELETE CASCADE`). `admin:*` is no longer checked against the key's own scopes, which never contain it; a `*` key or app password does not get past it because it is not a device key. Table: `native_admin_tokens` (migrations `0094` SQLite, `0018` PostgreSQL and MySQL).

## Step-up grants for B7

`createStepUpGrant` and `consumeStepUpGrant` take either `sessionToken` (web, unchanged) or `keyId` (native). A key-bound grant is stored with `session_hash = "key:<keyId>"`; real session hashes are SHA-256 hex, so a session can never spend a key's grant or the other way round. The B7 routes call:

```ts
await consumeStepUpGrant(env, { token: stepUpToken, userId: user.id, keyId: key.keyId, action: "admin.password_reset", targetUserId: account.id });
```

Wrong action, another target, another key, another actor, an expired or used grant, or a changed security version of actor or target all return `false`.

## Tests

`node --test tests/native-b2.test.mjs` runs the routes, the verifier and the grants against SQLite with the real TOTP and recovery-code checks.

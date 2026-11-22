# Native app API: domains and routing administration (B8)

Routes under `/api/v1/admin/domains/**` and `/api/v1/admin/routing-rules/**`. Every route is a thin wrapper: `authenticateNativeRequest(env, request, "admin:domains")` (see `docs/native-api-b2.md`), then the same handler the web session route calls. The shared handlers live in `src/lib/domains/admin-domains.ts`, `admin-providers.ts` and `admin-routing-rules.ts`; the web routes under `/api/domains/**` and `/api/routing-rules/domain/**` call them too, so validation, permission checks and stored results cannot drift. The existing `/api/v1/domains` (admin API key) is unchanged.

## Authentication

- Device key (`Authorization: Bearer ep_...`) plus the header `X-Tarle-Admin-Token` from `POST /api/v1/me/admin-session`. The token must list `admin:domains`, which only an admin with `canManageDomains` (or the primary admin) gets. A key without it is `403 { "error": "Admin token required" }`, a wrong token `403 { "error": "Invalid admin token" }`, no or an invalid key `401`.
- A demotion (`canManageDomains` removed) closes the token on the next request (`403`).
- The handlers repeat the web checks: `canManageDomains` on every mutation, health and tracking reads; the domain must be the caller's own (`404` otherwise); routing rules use `getAdminDomain` (`403 Domain management permission is required`). The session `Origin` check does not apply to native requests.
- A malformed JSON body is `400` (the web routes now answer the same way; before, `POST /api/domains`, `POST /api/domains/check` and rule create or update failed with `500`).

## Domains

| Route | Same as web | Notes |
| --- | --- | --- |
| `GET /api/v1/admin/domains[?includeDns=true]` | `GET /api/domains` | `{ domains, dns? }`; `dns` is a per-domain status summary |
| `POST /api/v1/admin/domains` | `POST /api/domains` | connect: `{ hostname, enableRouting?, enableSending?, replaceMxRecords?, skipDns?, receivingProvider?, sendingProvider? }` |
| `POST /api/v1/admin/domains/check` | `POST /api/domains/check` | `{ hostname }` answers `{ domain: { hostname, zone } }` or `502` when no Cloudflare zone exists |
| `GET`, `PATCH`, `DELETE /api/v1/admin/domains/[id]` | `/api/domains/[id]` | `PATCH { dnsSkipped: boolean }` |
| `GET /api/v1/admin/domains/[id]/dns` | `GET /api/domains/[id]/dns` | records the domain needs and their state |
| `GET`, `POST /api/v1/admin/domains/[id]/health` | `/api/domains/[id]/health` | `GET` compares DNS with what the providers need; `POST { keys: string[] }` (1 to 50) applies the repairs the admin picked from the keys `GET` returned |
| `GET`, `PUT /api/v1/admin/domains/[id]/fallback` | `/api/domains/[id]/fallback` | `{ fallback: provider[] }`, the ordered sending providers tried when the main one is over its limit or down |
| `GET`, `PUT /api/v1/admin/domains/[id]/tracking` | `/api/domains/[id]/tracking` | `PUT { hostname: string \| null }`, the host serving read-receipt pixels; it must be the domain or a subdomain (`400`), a host used by another domain is `409` |
| `GET`, `PUT`, `DELETE /api/v1/admin/domains/[id]/bimi` | `/api/domains/[id]/bimi` | `PUT { svg: string }`. At most 32 KB: a larger SVG is `400` with the size message, a body whose `Content-Length` is over 64 KB is `413`. Invalid SVG Tiny PS is `400` |

## Providers (no credentials)

| Route | Same as web | Notes |
| --- | --- | --- |
| `GET /api/v1/admin/domains/[id]/sending` | `GET /api/domains/[id]/sending` | which sending providers still have configuration for the domain |
| `PUT /api/v1/admin/domains/[id]/sending` | `PUT /api/domains/[id]/sending` | `{ provider: "none"\|"cloudflare"\|"resend"\|"ses"\|"brevo"\|"mailjet"\|"smtp", replaceMx? }` |
| `DELETE /api/v1/admin/domains/[id]/sending` | `DELETE /api/domains/[id]/sending` | `{ target: "cloudflare"\|"resend"\|"ses" }`; not the provider in use (`400`) |
| `GET`, `PUT`, `DELETE /api/v1/admin/domains/[id]/receiving` | `/api/domains/[id]/receiving` | `PUT { provider: "none"\|"cloudflare"\|"resend"\|"ses" }`, `DELETE { target }` |
| `GET`, `POST /api/v1/admin/domains/[id]/receiving/[provider]` | `/api/domains/[id]/receiving/[provider]` | `provider` is `resend` or `ses` for `GET` (setup checklist, `{ credentials: false }` when the instance has no AWS keys), `cloudflare`, `resend` or `ses` for `POST { replaceMx? }` |

**Credentials are web only.** On these provider routes (sending `PUT`, receiving `PUT`, receiving setup `POST`) a native body that contains a field whose name looks like a credential (`apiKey`, `secret...`, `password`, `token`, `credential`, `smtp...`, `username`, `auth...`, also nested up to three levels) is refused before anything is read or stored:

```json
400 { "error": "Provider credentials cannot be sent from the app. Enter them in the web administration.", "code": "credentials_web_only" }
```

The app only chooses which already configured provider is used. Resend keys, AWS keys and SMTP logins are entered in the web administration.

## MX conflicts

When another mail service's MX records would shadow the one being added, nothing is deleted and the answer is `409` with the records, so the app can show them and ask:

```json
409 { "error": "...", "code": "MX_CONFLICT", "records": [{ "content": "mx.other-mail.test", "priority": 10 }] }
```

- `PUT .../sending` with `cloudflare` (the provider choice is still saved) and `POST .../receiving/[provider]` answer this. Retry the same request with `replaceMx: true` after the admin confirmed; the foreign MX records are then deleted and replaced.
- Connecting a domain (`POST /api/v1/admin/domains`) answers `409 { error, code: "MX_RECORDS_CONFLICT" }`, plus `records` when the conflict is known per record (also on the web route). Retry with `replaceMxRecords: true` after confirmation.

## Domain routing rules

| Route | Same as web | Notes |
| --- | --- | --- |
| `GET /api/v1/admin/routing-rules?list=true` | `GET /api/routing-rules/domain?list=true` | the domains the caller can administer |
| `GET /api/v1/admin/routing-rules?domainId=` | `GET /api/routing-rules/domain?domainId=` | `{ rules, mailboxes }` by priority; `mailboxes` are the domain's mailboxes a rule may deliver to |
| `POST /api/v1/admin/routing-rules` | `POST /api/routing-rules/domain` | `domainRoutingRuleSchema`: `domainId`, `matchField`, `matchOperator`, `matchValue`, `action` (`store`, `forward`, `reject`), `mailboxId` (required for `store`), `forwardTo`, `keepCopy`, `rejectReason`, `priority` 0..1000, `enabled`, `name`. Answers `{ id }` |
| `PATCH`, `DELETE /api/v1/admin/routing-rules/[id]` | `/api/routing-rules/domain/[id]` | `PATCH` repeats the full body; the rule's own domain wins, a rule cannot move to another domain. A rule that is not a domain rule is `404` |

**Catch-all** is an ordinary domain rule, not a separate object: `matchValue: "*"` (`matchField: "recipient"`) with action `store` to a mailbox, or `forward`. Inbound mail is resolved in three phases (`src/lib/email/routing.ts`): `reject` rules first (block lists), then an exact mailbox or alias, then the remaining `store` and `forward` rules by descending priority. So a catch-all can never shadow a real mailbox, and a `reject` rule with `*` blocks everything for the domain.

## Not in B8 (web only)

Provider credentials (Resend key, AWS, SMTP), the Cloudflare per-record setup (`/api/domains/[id]/dns/setup`), SES and Resend domain registration routes (`/ses`, `/resend`).

## Tests

`tests/native-b8.test.mjs` runs the routes against in-memory SQLite with the real admin token flow and Cloudflare as a `fetch` mock that refuses every other host: parity with the web routes (list with DNS, check, get, rule create and list), `dnsSkipped` and delete, catch-all rule create, update and delete, `401` without key, `403` without or with a wrong token and after a demotion, an admin without `canManageDomains` (`admin:users` token only), credentials refused with `400`, `MX_CONFLICT` with records on sending and receiving (and `replaceMx` going through), the connect `MX_RECORDS_CONFLICT`, fallback, tracking and the BIMI size limit.

# Native app API: assistant (B18)

Routes under `/api/v1/agent/**`, scope `agent`. The native apps ask for it at sign-in (`POST /api/auth/device` with `"agent"` in `scopes`); it is granted like `mail:extras`. Device keys created before B18 do not carry it and get `403`; the apps ask the user to sign in again.

Every route is a thin wrapper:

1. `authenticateAgentRequest` checks the key: scope `agent`, and **no mailbox restriction**. A key limited to some mailboxes gets `403`, because the assistant reaches mail through ids it finds itself and cannot be limited tool by tool. Device keys never carry a restriction.
2. The same handler as the web route runs (`src/lib/agent/route-handlers.ts`). The web routes under `/api/agent/*` call these handlers too, after their session and origin checks, so validation, permissions, rate limits and responses cannot drift.

Differences from the web routes:

- Auth is the Bearer device key. Session cookies and the session `Origin` check do not apply.
- `POST /api/v1/agent/rewrite` has no web twin yet.

## Routes

| Route | Same as web | Notes |
| --- | --- | --- |
| `GET /api/v1/agent/availability` | `/api/agent/availability` | `{ enabled }` |
| `POST /api/v1/agent/chat` | `/api/agent/chat` | `{ mailboxId, conversationId?, text (1–4000), timeZone?, currentMessageId? }`. The answer is an NDJSON stream (`application/x-ndjson`) with the header `X-Conversation-Id`. Events: `conversation`, `text`, `reasoning`, `reclassify`, `tool` (`running`, `complete` with `result` and `recordId`, `failed`), `error`, `done`. A mailbox without read access `400`. `mailboxId: "all"` chats across every mailbox the user can read: list, search and `email_stats` (also `groupBy: "mailbox"`) cover them together, changes run in the mail's own mailbox, `draft_email` is refused, the server's default model applies; such conversations have ids starting `convall_` and are listed and read with `mailboxId=all` |
| `GET /api/v1/agent/conversations?mailboxId=` | `/api/agent/conversations` | newest 30 |
| `GET /api/v1/agent/conversations/[id]?mailboxId=` | same path under `/api/agent` | up to 200 rows; tool rows hold the JSON result |
| `DELETE /api/v1/agent/conversations/[id]` | same path under `/api/agent` | `{ ok: true }` |
| `POST /api/v1/agent/actions/confirm` | `/api/agent/actions/confirm` | `{ toolMessageId }` (the `recordId` of a `pending_approval` result) runs the move, mark-read or discard; already handled `409` |
| `POST /api/v1/agent/approvals` | `/api/agent/approvals` | `{ draftId, expectedRevision }` freezes an assistant draft for review (15 minutes); stale revision `409` |
| `GET /api/v1/agent/approvals/[id]` | same path under `/api/agent` | snapshot, `stale`, `unfamiliarRecipients` |
| `POST /api/v1/agent/approvals/[id]/confirm` | same path under `/api/agent` | sends or schedules the snapshot; changed, expired or unknown `409`. This is the only way an assistant draft leaves the server: `/api/send`, `/api/v1/send` and JMAP refuse it |
| `POST /api/v1/agent/transcribe?language=` | `/api/agent/transcribe` | raw WAV body, at most 8 MB; `{ text }`. Without Workers AI `503` |
| `GET /api/v1/agent/jobs?mailboxId=` | `/api/agent/jobs` | the caller's last 30 auto-draft jobs |
| `POST /api/v1/agent/jobs/[id]/retry` | same path under `/api/agent` | failed jobs only, otherwise `409` |
| `GET`, `PUT /api/v1/agent/settings` | `/api/agent/settings` | per-mailbox model, writing preferences, auto-drafts, skip rules, daily limit, reviewer; `PUT` needs manage rights |
| `POST /api/v1/agent/rewrite` | none | `{ mailboxId, text (1–8000), action, language? }` answers `{ text }`. `action` is `improve`, `shorten`, `expand`, `formal`, `friendly`, `fix` or `translate` (`language` required). Needs send permission in the mailbox; uses the mailbox's model and writing preferences; the text is passed as untrusted data; usage is recorded with source `rewrite`; same rate limit as chat |
| `POST /api/v1/agent/compose` | `POST /api/agent/compose` | `{ mailboxId, mode: "write" \| "revise", instruction (1–4000), body?, subject?, context? }` answers `{ subject, body }`; `subject` only when writing with an empty subject, otherwise null. `revise` needs a body. Needs send permission in the mailbox; the quoted mail in `context` and the draft are untrusted data; usage is recorded with source `compose`; own rate limit `compose:<user>` |

## Tests

`tests/native-b18.test.mjs` runs the routes, and the web settings and jobs routes, against in-memory SQLite. The real AI SDK drives a mock language model.

- **Keys:** the scope is granted only when asked; requests without a key `401`, without the scope `403`, with a mailbox restriction `403`.
- **Chat:** streams NDJSON, saves a draft that stays a draft, and keeps the history; another user's mailbox is refused.
- **Approvals:** created with a stale revision `409`; confirmed with an unknown id `409`.
- **Actions:** a move or mark-read waits as `pending_approval` and runs only through `actions/confirm`.
- **Settings and jobs:** answer exactly like the web routes; jobs can be retried.
- **Rewrite:** the prompt wrapping, usage recording and every error status.
- **Transcribe:** needs Workers AI and passes the language on.

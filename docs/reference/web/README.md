# Web app reference (plans/01 M0.3)

What the web app of Tarle Mail offers, route by route, and where the native apps mirror it. Built on 24.11.2026 from the route files and navigation components of the web repo (`src/app`, `src/components`, branch `native-api`, commit `4a32165`), not from running the app.

## What this is, and what is missing

M0.3 asks for a screenshot inventory with a light and a dark screenshot of every page. **There are no screenshots here.** Starting the web app and taking about 60 screenshots needs a running instance with seeded data (`scripts/contract-server.sh`) and a browser; that was not part of this pass. Until the screenshots exist, M0.3 is only half met. This file is the checklist for them: every route below needs one light and one dark screenshot in `docs/reference/web/<area>/`.

Native comparison for the macOS and iOS apps is in `docs/FEATURE_PARITY.md`.

## Navigation

- **Mail sidebar** (`components/dashboard-nav.tsx`): Compose, Inbox, Starred, Snoozed, Sent, Scheduled (only when a scheduled message exists), Drafts, Archived, Spam, Trash; Drafts, Archived, Spam and Trash sit under "More". Below: custom folders (create, colour) and the mailbox switcher. Each entry shows a count.
- **Settings sidebar** (`components/settings/settings-nav-utils.ts`): Personal (Account, Inbox, Security, API keys, App passwords, Rules), Mailbox (Mailboxes, Import, Export).
- **Admin sidebar** (`components/admin-nav.tsx`): Overview, Mailboxes, Domains, Routing, Webhooks, Spam filter, API keys, General, Agent, Accounts, Activity, Usage, Backups, Branding. Some entries need the primary admin or the domains right.
- **Header**: search field, command palette (`components/command-palette`, `components/shortcuts`), language, theme.
- **Keyboard**: single-key shortcuts with a help dialog (`components/shortcuts`), configurable under Settings › Inbox (`components/settings/inbox-shortcuts-settings.tsx`).

## Routes and flows

### Mail (`src/app/(dashboard)`)

| Route | What it does | Native |
| --- | --- | --- |
| `/inbox`, `/starred`, `/snoozed`, `/scheduled`, `/drafts`, `/sent`, `/archived`, `/spam`, `/trash` (each with `[messageId]`) | Message list with the open message beside it (two-column reading, `use-two-column-reading.ts`). List rows swipe and have row actions; bulk toolbar for several rows; optional conversation view that groups the list by thread (`use-conversation-view.ts`). | macOS three columns, iOS stack or split view. Conversation mode of the list: macOS built, iOS in progress (25.11.2026). |
| `/folders/[folderId]` (with `[messageId]`) | Custom folder, same list. Folders are created and coloured in the sidebar. | Same on both. |
| `/compose` | Full-page or floating composer: recipients with suggestions, rich text, attachments with the attachment policy, templates, schedule send, track opens, undo send. | macOS composer window, iOS sheet or iPad window. |
| `/contacts` | Contacts per mailbox, search, block list. | macOS Contacts column, iOS Contacts tab. |
| `/rules` | Redirects to `/settings/account`; the rules live under `/settings/rules`. | Settings › Rules. |
| `/import-export` | Import and export of messages. | Web-only. |
| `/agent/calendar-review`, `/agent/review/[id]` | Review of drafts the AI agent made. | Not planned (M10, optional). |

Message detail pieces that the native readers mirror: conversation thread, per-message actions, snooze dialog, conversation notes, follow-up chip, sender check notice (SPF, DKIM, DMARC, BIMI logo), mailing-list banner with unsubscribe, spam score details, remote-content banner (load once, always for this sender), attachment cards with a viewer, "scheduled send" banner with reschedule, open tracking status.

### Settings (`src/app/(settings)/settings`)

`/settings/account` (profile, avatar, time zone, signature, language), `/settings/inbox` (appearance, browser and push notifications, compose defaults, reading layout, threading, shortcuts, auto-reply, mailbox order, recipient addresses, remote content, spam, trash retention), `/settings/security` (password, passkeys, two-step verification, devices), `/settings/app-passwords`, `/settings/api-keys`, `/settings/rules` (inbox rules and domain routing), `/settings/mailboxes` and `/settings/mailboxes/[id]`, `/settings/import`, `/settings/export`, `/settings/import-export`, `/settings/auto-reply`.

Native: General, Reading, Compose, Signatures, Auto-Reply, Rules, Forwarding, Spam, Trash, Devices, Security (links to the web page) in the settings of both apps. Web-only: password, passkeys, TOTP setup, app passwords, API keys, import, export.

### Drive (`src/app/(drive)/drive`)

One page with the root and shared views (`/drive`, `/drive?view=shared`, `/drive?folder=<id>`), breadcrumbs, upload (drag and drop), new folder, rename, move, trash and restore, sharing dialog with people and a public link, storage bar. Public link page: `/d/[token]`.

Native: Drive column (macOS) and Drive tab (iOS). The public link page stays in the browser.

### Administration (`src/app/(admin)`)

`/admin` (overview), `/accounts`, `/accounts/[id]`, `/accounts/[id]/password`, `/accounts/[id]/permissions`, `/accounts/[id]/mailboxes`, `/mailboxes`, `/mailboxes/[id]`, `/domains`, `/routing`, `/spam-filter`, `/general`, `/branding`, `/usage`, `/ai-usage`, `/activity`, `/audit-logs`, `/api-keys`, `/backups`, `/webhooks`, `/agent`.

Native: Users, Mailboxes and sharing, Domains, Routing rules and System (general, providers, usage, AI usage, audit, activity, webhooks, backups). Web-only: provider credentials (`/domains`), branding, backup restore and download, API keys, transferring the primary admin, the spam filter and the agent page.

### Sign-in and setup (`src/app/(auth)`)

`/login`, `/register`, `/forgot-password`, `/reset-password`, `/onboarding`, `/setup`, `/setup/passkey`. The apps use `POST /api/auth/device` instead of the login page; passkey-only accounts use an app password.

### Public and external routes

`/d/[token]` (shared Drive link), `/book/[userId]`, `/book/[userId]/[eventId]`, `/c/[username]`, `/c/[username]/[slug]` (booking pages, deferred in the apps), `/bimi/<host>.svg`, `/api/i/<token>.gif` (open tracking), `/jmap`, `/mcp`, calendar feed. These skip Cloudflare Access (`src/lib/security/access-bypass.ts`).

### Calendar (`src/app/(calendar)`)

`/calendar`, `/booking`. Deferred in both apps (decision of 22.11.2026).

## Server routes behind the flows

The apps call the key-authenticated `/api/v1` routes, which wrap the same handlers as the session routes under `/api/*`. The list with scopes is in `docs/api.md` of the web repo ("Native app routes").

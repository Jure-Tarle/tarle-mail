# Web app reference (plans/01 M0.3)

What the web app of Tarle Mail offers, route by route, and where the native apps mirror it. Built on 24.11.2026 from the route files and navigation components of the web repo (`src/app`, `src/components`, branch `native-api`, commit `4a32165`).

## What this is

M0.3 asks for a screenshot inventory with a light and a dark screenshot of every page. The route text below was built on 24.11.2026 from the route files and navigation components of the web repo (`src/app`, `src/components`, branch `native-api`, commit `4a32165`). The screenshots were taken on 25.11.2026 from the running web app (version 0.5.5, web repo branch `native-api`, commit `42923e6`) with the native test fixtures, see "Screenshots".

Native comparison for the macOS and iOS apps is in `docs/FEATURE_PARITY.md`.

## Screenshots

102 PNG files, 1440 x 900 at 1x, about 10 MB in total: one light and one dark file per route, in `mail/`, `contacts/`, `settings/`, `drive/` and `admin/`. File names are `<name>-light.png` and `<name>-dark.png`.

How they were made: the local contract server (`scripts/contract-server.sh`, disposable D1 and R2 state) with the native test fixtures of the web repo (`docs/native-test-fixtures.md`: made-up `.test` accounts, not real data), signed in through the login page as `user@native.test` (mail, contacts, settings), `drive@native.test` (Drive) and the demo admin (administration), captured with Playwright 1.64 on Google Chrome (headless, English, Europe/Berlin), dark mode through the emulated colour scheme `dark`. The dev script of the web repo fixes port 3000, so `CONTRACT_PORT` alone does not move the server: the dev server was started by hand on port 3100 against the same disposable state, and `contract-server.sh seed` was run with `CONTRACT_PORT=3100`.

What they show, and what they do not:

- Data is the fixture data (500 messages, 4 shared mailboxes, Drive fixtures); names, dates and counts are test values. The remote-content banner, the sender check notice and the mailing-list banner of a message were not captured separately.
- The settings pages show the first screen only (1440 x 900, no scroll); long pages such as `/settings/inbox` continue below the fold.
- Dialogs and flows beyond the Drive share dialog and the command palette (snooze dialog, schedule send, folder creation, the Drive upload, the admin forms) are not captured.
- The admin overview shows "Application update" checks as missing because the dev server has no Cloudflare Worker configuration.
- `/settings/api-keys`, `/settings/auto-reply`, the calendar, booking pages and the sign-in pages are not part of M0.3 and not captured.

| Route | Screenshot |
| --- | --- |
| `/inbox` | [light](mail/inbox-light.png), [dark](mail/inbox-dark.png) |
| `/inbox/[messageId]` (conversation of 4 messages) | [light](mail/conversation-light.png), [dark](mail/conversation-dark.png) |
| `/inbox/[messageId]` (message with attachments) | [light](mail/message-attachments-light.png), [dark](mail/message-attachments-dark.png) |
| `/starred` | [light](mail/starred-light.png), [dark](mail/starred-dark.png) |
| `/snoozed` | [light](mail/snoozed-light.png), [dark](mail/snoozed-dark.png) |
| `/scheduled` | [light](mail/scheduled-light.png), [dark](mail/scheduled-dark.png) |
| `/drafts` | [light](mail/drafts-light.png), [dark](mail/drafts-dark.png) |
| `/sent` | [light](mail/sent-light.png), [dark](mail/sent-dark.png) |
| `/archived` | [light](mail/archived-light.png), [dark](mail/archived-dark.png) |
| `/spam` | [light](mail/spam-light.png), [dark](mail/spam-dark.png) |
| `/trash` | [light](mail/trash-light.png), [dark](mail/trash-dark.png) |
| `/folders/[folderId]` (custom folder) | [light](mail/folder-light.png), [dark](mail/folder-dark.png) |
| `/compose` | [light](mail/compose-light.png), [dark](mail/compose-dark.png) |
| Search (header field, `/` then a query) | [light](mail/search-light.png), [dark](mail/search-dark.png) |
| Command palette (Ctrl+K) | [light](mail/command-palette-light.png), [dark](mail/command-palette-dark.png) |
| `/contacts` | [light](contacts/contacts-light.png), [dark](contacts/contacts-dark.png) |
| `/settings/account` | [light](settings/account-light.png), [dark](settings/account-dark.png) |
| `/settings/inbox` | [light](settings/inbox-light.png), [dark](settings/inbox-dark.png) |
| `/settings/security` | [light](settings/security-light.png), [dark](settings/security-dark.png) |
| `/settings/app-passwords` | [light](settings/app-passwords-light.png), [dark](settings/app-passwords-dark.png) |
| `/settings/rules` | [light](settings/rules-light.png), [dark](settings/rules-dark.png) |
| `/settings/mailboxes` | [light](settings/mailboxes-light.png), [dark](settings/mailboxes-dark.png) |
| `/settings/import` | [light](settings/import-light.png), [dark](settings/import-dark.png) |
| `/settings/export` | [light](settings/export-light.png), [dark](settings/export-dark.png) |
| `/settings/mailboxes/[id]` (shared mailbox) | [light](settings/mailboxes-detail-light.png), [dark](settings/mailboxes-detail-dark.png) |
| `/drive` (My Drive) | [light](drive/drive-root-light.png), [dark](drive/drive-root-dark.png) |
| `/drive?view=attachments` | [light](drive/drive-attachments-light.png), [dark](drive/drive-attachments-dark.png) |
| `/drive?view=shared` | [light](drive/drive-shared-light.png), [dark](drive/drive-shared-dark.png) |
| `/drive?view=trash` | [light](drive/drive-trash-light.png), [dark](drive/drive-trash-dark.png) |
| `/drive?folder=<id>` (folder) | [light](drive/drive-folder-light.png), [dark](drive/drive-folder-dark.png) |
| `/drive?folder=<id>` (nested) | [light](drive/drive-subfolder-light.png), [dark](drive/drive-subfolder-dark.png) |
| Drive share dialog (row menu, Share) | [light](drive/drive-share-dialog-light.png), [dark](drive/drive-share-dialog-dark.png) |
| `/d/[token]` (public link, no sign-in) | [light](drive/public-link-light.png), [dark](drive/public-link-dark.png) |
| `/admin` | [light](admin/admin-light.png), [dark](admin/admin-dark.png) |
| `/general` | [light](admin/general-light.png), [dark](admin/general-dark.png) |
| `/branding` | [light](admin/branding-light.png), [dark](admin/branding-dark.png) |
| `/domains` | [light](admin/domains-light.png), [dark](admin/domains-dark.png) |
| `/mailboxes` | [light](admin/mailboxes-light.png), [dark](admin/mailboxes-dark.png) |
| `/mailboxes/[id]` | [light](admin/mailboxes-detail-light.png), [dark](admin/mailboxes-detail-dark.png) |
| `/accounts` | [light](admin/accounts-light.png), [dark](admin/accounts-dark.png) |
| `/accounts/[id]` | [light](admin/accounts-detail-light.png), [dark](admin/accounts-detail-dark.png) |
| `/accounts/[id]/password` | [light](admin/accounts-password-light.png), [dark](admin/accounts-password-dark.png) |
| `/accounts/[id]/permissions` | [light](admin/accounts-permissions-light.png), [dark](admin/accounts-permissions-dark.png) |
| `/routing` | [light](admin/routing-light.png), [dark](admin/routing-dark.png) |
| `/spam-filter` | [light](admin/spam-filter-light.png), [dark](admin/spam-filter-dark.png) |
| `/usage` | [light](admin/usage-light.png), [dark](admin/usage-dark.png) |
| `/ai-usage` | [light](admin/ai-usage-light.png), [dark](admin/ai-usage-dark.png) |
| `/activity` | [light](admin/activity-light.png), [dark](admin/activity-dark.png) |
| `/api-keys` | [light](admin/api-keys-light.png), [dark](admin/api-keys-dark.png) |
| `/backups` | [light](admin/backups-light.png), [dark](admin/backups-dark.png) |
| `/webhooks` | [light](admin/webhooks-light.png), [dark](admin/webhooks-dark.png) |
| `/audit-logs` | Redirects to `/activity` (`src/app/(admin)/audit-logs/page.tsx`), so the screenshot of `/activity` stands for it: [light](admin/activity-light.png), [dark](admin/activity-dark.png) |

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

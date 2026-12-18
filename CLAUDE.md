# Tarle Mail

Self-hosted mail on Cloudflare Workers: a fork of Mailflare (AGPL-3.0, keep `LICENSE` and
`NOTICE.md`) with the Team features unlocked. Next.js App Router on Workers via vinext, D1, R2,
Queues, Workers AI. Live at mail.tarle.de behind Cloudflare Access.

## Commands

- Dev server: `npm run dev` (port 3000, `--strictPort`). Local data: `npm run db:migrate:local`,
  then log in as `admin@example.com` / `demo-password-change-me`. Inspect or seed local D1 with
  `npx wrangler d1 execute DB --local --command "…"`.
- Typecheck: `npx tsc --noEmit`. Lint: `npm run lint` (`vp lint`, warnings are pre-existing).
- Unit tests: `node --test tests/*.test.mjs` (there is no `npm test`). E2E: `npm run test:e2e`
  (Playwright, `tests/e2e`).
- The migration bundle `src/lib/migrations/bundle*.json` is generated and git-ignored: run
  `npm run db:bundle` after pulling a new migration, or the bundle test fails.
- The vite dev server cannot reach remote bindings (Workers AI); verify AI features with a throwaway
  worker under `wrangler dev --remote`.

## Native apps (`native/`)

- The iOS and macOS apps (SwiftUI, XcodeGen) live in `native/`, with their own notes in
  `native/CLAUDE.md`; run their commands from `native/`. They use the `/api/v1` routes, so a route
  change and the app change that needs it can go in one pull request.
- `native/` is not part of the Worker: it is excluded from lint, Docker and the deploy workflow, so a
  push to `main` that only changes `native/` does not redeploy.

## Workflow

- Every change gets its own branch from an up-to-date `main` and ends in a pull request.
- Never push to `main`, merge pull requests, deploy, or set Worker secrets: the owner does that.
  Deploy command for the owner: `CLOUDFLARE_ACCOUNT_ID=416bb9578035bf679fb43bec98d395c8 npm run deploy`
  from `main`. The wrangler login sees two accounts, so the account id is required.
  `.github/workflows/deploy.yml` deploys every push to `main` (checks, remote D1 migrations,
  deploy), so merging a pull request deploys it; setup in `docs/deploy-pipeline.md`.
- Verify UI changes in a real browser (Playwright with `channel: "chrome"`) in light and dark, at
  desktop, 1024 px and 390 px, before reporting them done.

## Database

- Schema in `src/db/schema/index.ts`; migrations are hand-written per dialect in
  `drizzle/migrations` (D1), `drizzle/migrations-pg` and `drizzle/migrations-mysql`, each with its
  journal entry, then `npm run db:bundle`.
- A new table must also be added to the backup lists (`src/lib/backups/export.ts` and the table
  groups); tests fail otherwise.

## Quirks that cost time

- Dark mode works by remapping Tailwind's neutral, white and blue utilities under `.dark` in
  `src/app/globals.css`. `bg-white`, `text-neutral-*` and `--color-white` flip in dark mode, and
  so does `text-white/90`. Colours that must not flip (a dark capsule, chart colours) need an
  arbitrary hex value or a CSS variable defined for both themes.
- i18n keys are flat (`"area.key": "…"`) in `src/lib/i18n/en.json`; add every new key to all
  `public/locales/*.json` too (English text there, German translated in `de.json`).
- Workers AI Whisper rejects WebM; the client re-encodes dictation to 16 kHz WAV.
- Mailboxes have `useAllDomains`: when on, the username receives and sends on every active domain.
  New mailboxes start with it off.

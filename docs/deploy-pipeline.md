# Deploy pipeline

`.github/workflows/deploy.yml` deploys every push to `main`. Pull requests are merged into
`main`, so a merge is a deploy. The job runs lint, the type check and the unit tests, applies
the remote D1 migrations, then builds and runs `wrangler deploy`. A failing check stops the
deploy before anything changes. The job can also be started by hand under Actions → Deploy →
Run workflow.

## One-time setup

1. Create a Cloudflare API token at dash.cloudflare.com → My Profile → API Tokens → Create
   Token, from the template "Edit Cloudflare Workers". Add the permission Account → D1 → Edit.
   Limit it to the account `416bb9578035bf679fb43bec98d395c8` and the zone `tarle.de`.
2. Store it as a repository secret (the command asks for the value, so it stays out of the
   shell history):

   ```bash
   gh secret set CLOUDFLARE_API_TOKEN --repo Jure-Tarle/tarle-mail
   ```

3. Optional: under Settings → Environments → production, add yourself as a required reviewer.
   Each deploy then waits for one click in GitHub.

Worker secrets (`wrangler secret put`) are not touched by a deploy. Cloudflare Access changes
(`scripts/setup-access.mjs`) still run by hand.

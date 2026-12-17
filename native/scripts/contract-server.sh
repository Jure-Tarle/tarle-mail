#!/usr/bin/env bash
# Starts a local Tarle Mail web server with the native test fixtures for the contract tests (plans/01 M0.2).
#
#   scripts/contract-server.sh start   start the server (if not running), seed, write .contract.env
#   scripts/contract-server.sh seed    reseed a running server and rewrite .contract.env
#   scripts/contract-server.sh status  report whether the server we started is up
#   scripts/contract-server.sh stop    stop the server we started (pidfile), nothing else
#
# Environment:
#   WEB_DIR                   web repo with the /api/v1 routes (default ~/VSCode/mail-tarle-native)
#   CONTRACT_PORT             default 3000 (the web dev script fixes it; the fixtures docs assume it)
#   CONTRACT_START_TIMEOUT    seconds to wait for the port (default 300: a cold Vite dependency scan takes minutes)
#   CONTRACT_PERSIST_DIR      the disposable D1/R2 state (default .contract/state); set it with CONTRACT_PORT when `seed`
#                             targets a server started by hand on another port against another state
#
# `seed` also gives the primary admin and the delegated admin the fixture TOTP secret (the admin session needs one; see
# enable_admin_totp) and writes the admin and Drive fixture values to .contract.env.
#
# Everything the script writes lives in the app repo under .contract/ and .contract.env (both gitignored):
# the server log, the pidfile, a disposable D1/R2 state (so the web repo's own .wrangler state stays untouched)
# and the seed response. The credentials are the documented test-only fixtures (docs/native-test-fixtures.md
# in the web repo), never real secrets.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WEB_DIR="${WEB_DIR:-$HOME/VSCode/mail-tarle-native}"
PORT="${CONTRACT_PORT:-3000}"
TIMEOUT="${CONTRACT_START_TIMEOUT:-300}"
BASE_URL="http://localhost:$PORT"

STATE_DIR="$ROOT/.contract"
PIDFILE="$STATE_DIR/server.pid"
LOGFILE="$STATE_DIR/server.log"
PERSIST_DIR="${CONTRACT_PERSIST_DIR:-$STATE_DIR/state}"
SEED_JSON="$STATE_DIR/seed-native.json"
ENV_FILE="$ROOT/.contract.env"

die() { echo "contract-server: $*" >&2; exit 1; }

server_pid() {
  [[ -f "$PIDFILE" ]] || return 1
  local pid
  pid="$(cat "$PIDFILE")"
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null && echo "$pid"
}

port_answers() { curl -s -o /dev/null -m 30 "$BASE_URL/login"; }

start_server() {
  if server_pid >/dev/null; then
    echo "contract-server: already running (pid $(server_pid))"
    return
  fi
  rm -f "$PIDFILE"
  [[ -f "$WEB_DIR/package.json" ]] || die "WEB_DIR '$WEB_DIR' is not the web repo (no package.json)"
  if port_answers; then
    die "port $PORT already answers and it is not our server (no live pidfile); stop it first"
  fi
  mkdir -p "$STATE_DIR"

  # The dev server needs no secrets: it runs on miniflare with local D1 and R2. It only needs the migrations,
  # applied to a disposable state directory that the Vite plugin reads through TARLE_MAIL_TEST_STATE_PATH.
  echo "contract-server: applying migrations to $PERSIST_DIR"
  (cd "$WEB_DIR" && npx --no-install wrangler d1 migrations apply DB --local --persist-to "$PERSIST_DIR") \
    >"$STATE_DIR/migrate.log" 2>&1 || { tail -20 "$STATE_DIR/migrate.log" >&2; die "migrations failed (see $STATE_DIR/migrate.log)"; }

  echo "contract-server: starting dev server in $WEB_DIR (log: $LOGFILE)"
  # `set -m` makes the background job a process group leader, so `stop` can end npm, vp and the Vite workers together.
  set -m
  (cd "$WEB_DIR" && TARLE_MAIL_TEST_STATE_PATH="$PERSIST_DIR" exec npm run dev -- --strictPort) >"$LOGFILE" 2>&1 &
  echo $! >"$PIDFILE"
  set +m

  local waited=0
  until port_answers; do
    server_pid >/dev/null || { tail -25 "$LOGFILE" >&2; rm -f "$PIDFILE"; die "dev server exited before the port opened"; }
    if (( waited >= TIMEOUT )); then
      tail -25 "$LOGFILE" >&2
      stop_server
      die "port $PORT did not answer within ${TIMEOUT}s"
    fi
    sleep 2
    waited=$((waited + 2))
  done
  echo "contract-server: port $PORT answers after ${waited}s"
}

post_seed() {
  local path="$1" out="$2" code
  code="$(curl -s -m 280 -X POST "$BASE_URL$path" -o "$out" -w '%{http_code}')" || die "POST $path failed (see $LOGFILE)"
  [[ "$code" == 2* ]] || { head -c 400 "$out" >&2; echo >&2; die "POST $path answered $code (see $LOGFILE)"; }
}

seed() {
  port_answers || die "no server on $BASE_URL; run 'start' first"
  mkdir -p "$STATE_DIR"
  echo "contract-server: seeding demo data and native fixtures (reset)"
  # The demo reset deletes the demo admin, who owns the native fixtures, so the native seed always follows.
  post_seed "/api/seed?reset=1" "$STATE_DIR/seed-demo.json"
  post_seed "/api/seed/native?reset=1" "$SEED_JSON"
  write_env
  enable_admin_totp
  echo "contract-server: wrote $ENV_FILE"
}

# The fixtures give no admin a second factor, but POST /api/v1/me/admin-session needs a TOTP code (403 totp_required
# otherwise), so no admin route could be called. This gives the primary admin and the delegated admin the documented
# fixture secret directly in the disposable database; requireSecondFactor stays off, so the device login is unchanged.
enable_admin_totp() {
  local db
  db="$(ls "$PERSIST_DIR"/v3/d1/miniflare-D1DatabaseObject/*.sqlite | grep -v '/metadata.sqlite$' | head -1)"
  [[ -n "$db" ]] || die "no D1 database under $PERSIST_DIR"
  local secret
  secret="$(grep '^TM_MFA_TOTP_SECRET=' "$ENV_FILE" | cut -d= -f2-)"
  sqlite3 "$db" ".timeout 5000" \
    "UPDATE users SET totp_secret='$secret', totp_enabled=1, totp_confirmed_at=strftime('%s','now') WHERE email IN ('admin@example.com','delegated-admin@native.test');" \
    || die "could not enable the admin second factor in $db"
  echo "TM_ADMIN_TOTP_SECRET=$secret" >>"$ENV_FILE"
}

# Turns the seed response into KEY=value lines. Node is there anyway (the web repo needs it).
write_env() {
  node - "$SEED_JSON" "$BASE_URL" "$ENV_FILE" <<'NODE'
const fs = require("node:fs");
const [seedPath, baseUrl, envPath] = process.argv.slice(2);
const seed = JSON.parse(fs.readFileSync(seedPath, "utf8"));
const lines = [`TM_CONTRACT_SERVER=${baseUrl}`];
const put = (key, value) => {
  if (value === undefined || value === null || value === "") throw new Error(`seed response lacks ${key}`);
  lines.push(`${key}=${value}`);
};
const account = (name, prefix) => {
  const entry = seed.accounts[name];
  put(`${prefix}_EMAIL`, entry.email);
  if (entry.password) put(`${prefix}_PASSWORD`, entry.password); // the passkey-only account has none
  put(`${prefix}_MAILBOX_ID`, entry.mailboxId);
  put(`${prefix}_ID`, entry.id);
};
account("user", "TM_USER");
account("delegatedAdmin", "TM_DELEGATED_ADMIN");
account("mfa", "TM_MFA");
account("passkeyOnly", "TM_PASSKEY");
account("disabled", "TM_DISABLED");
account("drive", "TM_DRIVE");
account("noDrive", "TM_NODRIVE");
// The demo admin owns the fixture domains and shared mailboxes; it is the primary admin (admin:users, admin:domains, admin:system).
put("TM_ADMIN_EMAIL", seed.owner.email);
put("TM_ADMIN_PASSWORD", seed.owner.password);
put("TM_ADMIN_ID", seed.owner.id);
put("TM_DOMAIN_MAIN_ID", seed.domains.main.id);
put("TM_DOMAIN_ROUTING_ID", seed.domains.routing.id);
put("TM_SNOOZED_MESSAGE_ID", seed.snoozedMessageId);
put("TM_SCHEDULED_MESSAGE_ID", seed.scheduledMessageId);
put("TM_TEMPLATE_IDS", seed.templates.map((template) => template.id).join(","));
put("TM_ROUTING_CATCHALL_RULE_ID", seed.routing.catchAllRuleId);
put("TM_DRIVE_BIG_FILE_ID", seed.drive.bigFileId);
put("TM_DRIVE_PUBLIC_ITEM_ID", seed.drive.publicLink.itemId);
put("TM_DRIVE_PUBLIC_TOKEN", seed.drive.publicLink.token);
put("TM_MFA_TOTP_SECRET", seed.totp.secret);
put("TM_MFA_RECOVERY_CODES", seed.totp.recoveryCodes.join(","));
for (const box of seed.sharedMailboxes) {
  put(`TM_SHARED_${box.permission.toUpperCase()}_ID`, box.id);
  put(`TM_SHARED_${box.permission.toUpperCase()}_ADDRESS`, box.address);
}
put("TM_BULK_MAILBOX_ID", seed.bulkMailbox.id);
put("TM_BULK_MESSAGE_COUNT", seed.counts.bulkMessages);
fs.writeFileSync(envPath, lines.join("\n") + "\n", { mode: 0o600 });
NODE
}

stop_server() {
  local pid
  if ! pid="$(server_pid)"; then
    rm -f "$PIDFILE"
    echo "contract-server: not running"
    return
  fi
  # Only the process group this script started (the pidfile holds its leader).
  kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true
  fi
  rm -f "$PIDFILE"
  echo "contract-server: stopped (pid $pid)"
}

status() {
  local pid
  if pid="$(server_pid)"; then
    if port_answers; then echo "running: pid $pid, $BASE_URL answers"; else echo "starting or unhealthy: pid $pid, $BASE_URL does not answer"; return 1; fi
    [[ -f "$ENV_FILE" ]] && echo "env file: $ENV_FILE" || echo "env file missing (run 'seed')"
  else
    echo "stopped"
    return 3
  fi
}

case "${1:-}" in
  start) start_server; seed ;;
  seed) seed ;;
  stop) stop_server ;;
  status) status ;;
  *) echo "usage: $0 start|stop|seed|status" >&2; exit 2 ;;
esac

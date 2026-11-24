#!/usr/bin/env bash
# Runs the package's Contract tests against a local Tarle Mail server (docs/contract-tests.md): starts the server and seeds
# the B11 fixtures when none runs, runs `swift test --filter Contract`, keeps the log and stops the server it started.
#
#   scripts/test-contract.sh [log file]      default log: .agent/evidence/contract-live.log
#
# Environment: SWIFT_TEST_ARGS (extra `swift test` arguments, for example `--scratch-path .build/pkg`).
set -euo pipefail
cd "$(dirname "$0")/.."

LOG="${1:-.agent/evidence/contract-live.log}"
mkdir -p "$(dirname "$LOG")"

started=0
if ! scripts/contract-server.sh status >/dev/null 2>&1; then
  scripts/contract-server.sh start
  started=1
else
  scripts/contract-server.sh seed
fi
stop_server() { if (( started )); then scripts/contract-server.sh stop; fi; }
trap stop_server EXIT

status=0
# shellcheck disable=SC2086 # SWIFT_TEST_ARGS is a word list on purpose
TM_CONTRACT_ENV="$PWD/.contract.env" swift test --package-path shared/TarleMailKit ${SWIFT_TEST_ARGS:-} --filter Contract 2>&1 | tee "$LOG" || status=$?
exit "$status"

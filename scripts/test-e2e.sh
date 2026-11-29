#!/usr/bin/env bash
# Runs the E2E test plan of one app (XCUITests) when a local contract server is announced, and skips otherwise.
#
#   TM_CONTRACT_SERVER=http://localhost:3000 scripts/test-e2e.sh macos [xcodebuild arguments]
#   TM_CONTRACT_SERVER=http://localhost:3000 scripts/test-e2e.sh ios 'platform=iOS Simulator,name=iPhone 17e' [xcodebuild arguments]
#
# Arguments after the destination go to xcodebuild, for example `-only-testing:TarleMail-iOS-UITests/ContractSmokeUITests`
# (the one iOS test that signs in to the contract server, opens a message and signs out; without the server values it skips).
# The macOS UI tests take over the screen. xcodebuild hands the variables below to the test runner as TEST_RUNNER_*:
# TM_CONTRACT_SERVER, and the fixture account TM_USER_EMAIL and TM_USER_PASSWORD from the env file (TM_CONTRACT_ENV, default
# .contract.env, written by scripts/contract-server.sh; test-only values, never real secrets).
# Environment: XCODEBUILD_ARGS (extra xcodebuild arguments, for example `-derivedDataPath .build/dd`).
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${TM_CONTRACT_SERVER:-}" ]]; then
  echo "test-e2e: skipped, TM_CONTRACT_SERVER is not set (scripts/contract-server.sh start writes .contract.env)"
  exit 0
fi

case "${1:-}" in
  macos) scheme=TarleMail-macOS destination='platform=macOS'; shift 1 ;;
  ios) scheme=TarleMail-iOS destination="${2:?usage: test-e2e.sh ios <xcodebuild destination>}"; shift 2 ;;
  *) echo "usage: $0 macos | ios <destination> [xcodebuild arguments]" >&2; exit 2 ;;
esac

env_file="${TM_CONTRACT_ENV:-.contract.env}"
[[ -f "$env_file" ]] || { echo "test-e2e: $env_file not found (scripts/contract-server.sh start writes it)" >&2; exit 1; }
while IFS= read -r line; do
  case "$line" in
    TM_USER_EMAIL=* | TM_USER_PASSWORD=*) export "TEST_RUNNER_${line%%=*}=${line#*=}" ;;
  esac
done <"$env_file"

scripts/generate-project.sh
# shellcheck disable=SC2086 # XCODEBUILD_ARGS is a word list on purpose
TEST_RUNNER_TM_CONTRACT_SERVER="$TM_CONTRACT_SERVER" \
  xcodebuild test -project TarleMail.xcodeproj -scheme "$scheme" -destination "$destination" -testPlan E2E ${XCODEBUILD_ARGS:-} "$@"

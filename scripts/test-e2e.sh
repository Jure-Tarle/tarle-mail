#!/usr/bin/env bash
# Runs the E2E test plan of one app (XCUITests) when a local contract server is announced, and skips otherwise.
#
#   TM_CONTRACT_SERVER=http://localhost:3000 scripts/test-e2e.sh macos
#   TM_CONTRACT_SERVER=http://localhost:3000 scripts/test-e2e.sh ios 'platform=iOS Simulator,name=iPhone 17e'
#
# The macOS UI tests take over the screen. xcodebuild hands TM_CONTRACT_SERVER to the test runner as TEST_RUNNER_*.
# Environment: XCODEBUILD_ARGS (extra xcodebuild arguments, for example `-derivedDataPath .build/dd`).
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${TM_CONTRACT_SERVER:-}" ]]; then
  echo "test-e2e: skipped, TM_CONTRACT_SERVER is not set (scripts/contract-server.sh start writes .contract.env)"
  exit 0
fi

case "${1:-}" in
  macos) scheme=TarleMail-macOS destination='platform=macOS' ;;
  ios) scheme=TarleMail-iOS destination="${2:?usage: test-e2e.sh ios <xcodebuild destination>}" ;;
  *) echo "usage: $0 macos | ios <destination>" >&2; exit 2 ;;
esac

scripts/generate-project.sh
# shellcheck disable=SC2086 # XCODEBUILD_ARGS is a word list on purpose
TEST_RUNNER_TM_CONTRACT_SERVER="$TM_CONTRACT_SERVER" \
  xcodebuild test -project TarleMail.xcodeproj -scheme "$scheme" -destination "$destination" -testPlan E2E ${XCODEBUILD_ARGS:-}

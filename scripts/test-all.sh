#!/bin/bash
# Generate the project, run the package tests, build both apps. Stops at the first failure.
# The iOS build uses the generic simulator destination; never call simctl here.
#
# Offline or isolated runs: SWIFT_TEST_ARGS (for example `--scratch-path .build/pkg`) and XCODEBUILD_ARGS (for example
# `-derivedDataPath .build/dd -disableAutomaticPackageResolution`) are added to the commands below.
# The unit tests of the apps (`xcodebuild test -testPlan Unit`) and the E2E plans (scripts/test-e2e.sh) are not part of this.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> 1/4 generate project"
scripts/generate-project.sh
scripts/check-test-plans.sh

echo "==> 2/4 package tests"
# shellcheck disable=SC2086 # the argument variables are word lists on purpose
swift test --package-path shared/TarleMailKit ${SWIFT_TEST_ARGS:-}

echo "==> 3/4 build macOS"
# shellcheck disable=SC2086
xcodebuild build -project TarleMail.xcodeproj -scheme TarleMail-macOS -destination 'platform=macOS' ${XCODEBUILD_ARGS:-}

echo "==> 4/4 build iOS"
# shellcheck disable=SC2086
xcodebuild build -project TarleMail.xcodeproj -scheme TarleMail-iOS -destination 'generic/platform=iOS Simulator' ${XCODEBUILD_ARGS:-}

echo "==> all steps passed"

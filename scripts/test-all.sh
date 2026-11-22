#!/bin/bash
# Generate the project, run the package tests, build both apps. Stops at the first failure.
# The iOS build uses the generic simulator destination; never call simctl here.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> 1/4 generate project"
scripts/generate-project.sh

echo "==> 2/4 package tests"
swift test --package-path shared/TarleMailKit

echo "==> 3/4 build macOS"
xcodebuild build -project TarleMail.xcodeproj -scheme TarleMail-macOS -destination 'platform=macOS'

echo "==> 4/4 build iOS"
xcodebuild build -project TarleMail.xcodeproj -scheme TarleMail-iOS -destination 'generic/platform=iOS Simulator'

echo "==> all steps passed"

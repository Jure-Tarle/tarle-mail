@AGENTS.md

# Tarle Mail native apps: working notes

## Build and test

- Generate the Xcode project first: `scripts/generate-project.sh` (XcodeGen from `project.yml`; `TarleMail.xcodeproj` is not committed).
- Everything at once: `scripts/test-all.sh` (generate, test-plan check, package tests, macOS and iOS builds).
- Shared package: `swift test --package-path shared/TarleMailKit` (warnings are errors).
- macOS hosted tests: `xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-macOS -testPlan Unit -destination 'platform=macOS'`.
- iOS: `-scheme TarleMail-iOS -testPlan Unit` for unit tests, `-testPlan E2E` for UI tests, destination `platform=iOS Simulator,OS=latest,name=iPhone 17e`.
- Texts: `scripts/check-localization.sh` must pass (German and English for every key).
- Live contract tests: `scripts/test-contract.sh` starts the web app from the monorepo root (one level above `native/`) on port 3000, runs `--filter Contract`, stops it.

## Boundaries

- The apps live in `native/` of the tarle-mail monorepo; all commands here run from `native/`. Repo workflow (branches, pull requests, never `main`) is in the root `CLAUDE.md`. A change to the `/api/v1` routes and the app that uses it can land in one pull request.
- Minimum OS is macOS 27 and iOS 27; no availability checks for older systems.
- Test fakes and `-ui…` launch arguments stay inside `#if DEBUG`.
- Never pass `CODE_SIGNING_ALLOWED=NO` to unit tests: the Keychain test then fails with -34018.

## Quirks that cost time

- The disk is nearly full. Delete rebuildable `.build` folders and stale `~/Library/Developer/Xcode/DerivedData/TarleMail-*` after use; run one `xcodebuild` at a time.
- Offline builds in a new DerivedData folder: copy `SourcePackages` from the existing `TarleMail-*` DerivedData and pass `-disableAutomaticPackageResolution`.
- macOS XCUITests take over the screen and need an unlocked Mac with Developer Mode; do not run them unattended. The harness fix in `.agent/patches/T39-harness.patch` must be rebased before use.
- Parallel `xcodebuild` runs on the shared "iPhone 17e" simulator jam it; use a private simulator (`xcrun simctl create`) and delete it afterwards.
- `CONTRACT_PORT` does not move the web dev server (the web repo hard-codes port 3000).
- Run state, evidence and reviews live in `.agent/` (git-excluded).

#!/usr/bin/env bash
# Checks that the test plans (apps/*/Unit.xctestplan, apps/*/E2E.xctestplan) point at the targets of the generated project.
# A plan names its test targets by name and by the identifier XcodeGen gave them; when the identifier no longer matches
# (another XcodeGen version, a renamed target) Xcode shows the target as missing and runs nothing.
set -euo pipefail
cd "$(dirname "$0")/.."

[[ -d TarleMail.xcodeproj ]] || { echo "check-test-plans: no TarleMail.xcodeproj; run scripts/generate-project.sh first" >&2; exit 1; }

node - apps/macOS/Unit.xctestplan apps/macOS/E2E.xctestplan apps/iOS/Unit.xctestplan apps/iOS/E2E.xctestplan <<'NODE'
const fs = require("node:fs");
const path = require("node:path");
const schemesDir = "TarleMail.xcodeproj/xcshareddata/xcschemes";
const identifiers = new Map();
for (const file of fs.readdirSync(schemesDir)) {
  const xml = fs.readFileSync(path.join(schemesDir, file), "utf8");
  for (const match of xml.matchAll(/BlueprintIdentifier = "([0-9A-F]+)"[\s\S]*?BlueprintName = "([^"]+)"/g)) {
    identifiers.set(match[2], match[1]);
  }
}
let failed = false;
for (const plan of process.argv.slice(2)) {
  const targets = JSON.parse(fs.readFileSync(plan, "utf8")).testTargets;
  if (!targets.length) { console.error(`check-test-plans: ${plan} has no test target`); failed = true; }
  for (const { target } of targets) {
    const actual = identifiers.get(target.name);
    if (actual !== target.identifier) {
      console.error(`check-test-plans: ${plan}: ${target.name} has identifier ${actual ?? "(no such target)"}, the plan says ${target.identifier}`);
      failed = true;
    }
  }
}
if (failed) process.exit(1);
console.log("check-test-plans: all test plans match the generated project");
NODE

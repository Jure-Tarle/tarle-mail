#!/bin/bash
# Generates TarleMail.xcodeproj from project.yml. The project is not committed.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate --spec project.yml

#!/usr/bin/env bash
set -euo pipefail
command -v npx >/dev/null || { echo "Node.js mit npx wird benötigt." >&2; exit 1; }
npx skills@latest add https://github.com/AvdLee/SwiftUI-Agent-Skill --skill swiftui-expert-skill
npx skills@latest add emilkowalski/skills --skill apple-design
npx skills@latest add davidcafor/apple-hig-skill --skill apple-hig-skill
echo "Skills installiert. Quellen und Lizenzen vor Verwendung prüfen."

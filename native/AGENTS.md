# Projektregeln: Tarle Mail native Apps

## Umsetzungsstand

**Seit 22.11.2026 ist die Umsetzung freigegeben (Gate D).** Code entsteht in Wellen nach `plans/01`–`05`; Reihenfolge laut README. Jedes Paket wird erst nach Review und Prüfung committet, auf einem Branch, nie auf `main`. Das Xcode-Projekt wird mit XcodeGen aus `project.yml` erzeugt (`scripts/generate-project.sh`) und nicht eingecheckt. Server-Erweiterungen entstehen im Web-Repo auf einem eigenen Branch.

## Quellen und Priorität

- Tarle Mail Web `Jure-Tarle/tarle-mail` ist die Quelle der Produktwahrheit.
- Mailflare macOS `hieunc229/mailflare-macos` ist ein konkretes Desktop-Referenzprodukt, nicht die Quelle der Tarle-Mail-Feature-Liste.
- Die iOS-App wird nach dem macOS-Funktionsmodell geplant, aber nicht pixelgenau vom Mac kopiert.
- JMAP, Auth und zusätzliche REST-APIs ausschließlich nach der tatsächlich vorliegenden Implementierung dokumentieren.
- Änderungen aus Tarle-Mail-Web sind immer auf die Funktionsmatrix beider Apps abzugleichen.
- **Verboten:** Paymug-Lizenzcheck, Paymug-Aktivierung, Upstream-One-Click-Update zum Ersetzen des eigenen Forks.

## Vorgeschriebene Skills für spätere Umsetzung und Designreviews

- **SwiftUI Expert Skill:** https://github.com/AvdLee/SwiftUI-Agent-Skill, Skill `swiftui-expert-skill`. Für Architektur von Views, State, Listen, Navigation, Performance und Plattformunterschiede.
- **Apple HIG Skill:** https://github.com/davidcafor/apple-hig-skill, Skill `apple-hig-skill`. Für Plattformkonventionen, Accessibility, Struktur und native UI.
- **Apple Design:** https://github.com/emilkowalski/skills/tree/main/skills/apple-design, Skill `apple-design`. Ergänzend für Feedback, Gesten, Animationen und Bewegung; Beispiele aus Web-CSS nicht in SwiftUI kopieren.

Skills sind **vorgesehen und dokumentiert**, nicht automatisch als Abhängigkeiten installiert oder ausgeführt. Offizielle Apple Human Interface Guidelines haben Vorrang.

## Freigabecheck vor dem Codieren

Für jedes Feature erst Quelle und Serverroute, benötigte Berechtigung, macOS-Bedienfluss, iOS-Bedienfluss, Offlineverhalten, Datenschutz, Testfälle und Abnahmekriterien vervollständigen. Unbestätigte Punkte als offen kennzeichnen. Die Baupläne in `plans/` erfüllen diesen Check für die dort beschriebenen Pakete.
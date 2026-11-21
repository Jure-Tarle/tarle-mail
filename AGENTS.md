# Entwicklungsanweisungen für Tarle Mail App

## Verbindliche Produktentscheidungen

1. Die Web-App [Jure-Tarle/tarle-mail](https://github.com/Jure-Tarle/tarle-mail) ist Quelle der funktionalen Wahrheit. Vor dem Implementieren `README.md`, `NOTICE.md`, `docs/api.md`, `docs/access.md` und konkrete Serverrouten prüfen.
2. [Mailflare macOS](https://github.com/hieunc229/mailflare-macos) ist Referenz für das Desktop-Erlebnis, aber nicht die veraltete Server-Wahrheit.
3. **Nie eine Paymug-Lizenzprüfung, Lizenzaktivierung oder einen automatischen One-Click-Upstream-Ersatz implementieren.** Beide Mechanismen wurden absichtlich im Tarle-Mail-Fork entfernt.
4. **Echte SwiftUI-Apps**, kein WebView-Wrapper. Native Navigation, Systemelemente und bei Bedarf kleine AppKit/UIKit-Erweiterungen.
5. Kein Secret im Git, kein API-Token im UserDefaults, keine sensiblen Inhalte in Logs.
6. JMAP nur für die vom Server tatsächlich unterstützten Mailoperationen nutzen. Kalender, Drive, Booking, Admin und andere Bereiche über geprüfte REST-Verträge und eigene Auth-Scopes.
7. Keine Feature-Parität behaupten, bevor die Funktion unter iOS und macOS getestet wurde.

## Vor jeder SwiftUI-Arbeit die passenden Skills anwenden

- [SwiftUI Expert Skill](https://github.com/AvdLee/SwiftUI-Agent-Skill), `swiftui-expert-skill`.
- [Apple Design](https://github.com/emilkowalski/skills/tree/main/skills/apple-design), `apple-design` für Interaktion und Bewegung, aber nicht dessen Web-CSS-Beispiele.
- [Apple HIG Skill](https://github.com/davidcafor/apple-hig-skill), `apple-hig-skill`; Apple HIG ist die übergeordnete Referenz.

Installation: `bash scripts/install-skills.sh`. Fremde Skill-Inhalte vor Installation prüfen.

## Ablauf für Änderungen

- Zuerst betroffene Tarle-Mail-Routen, Datenmodelle und Berechtigungen auslesen.
- API-Vertrag und Risiken dokumentieren, dann native SwiftUI-Views und Geschäftslogik trennen.
- iPhone: kompakte Navigation, native Sheets, Dynamic Type, VoiceOver, Safe Areas.
- Mac: breite Sidebar, dreispaltiges Lesen, Tastaturkürzel, skalierbare Fenster, Menüs.
- Fehler, Leerzustände, Berechtigungen und Offlinefälle abdecken.
- `swift test --package-path Packages/TarleMailKit`, Xcode Builds auf beiden Targets und Tests auf realen Geräten.
- `docs/FEATURE_PARITY.md` und `docs/ROADMAP.md` aktualisieren.
# Tarle Mail App

Native Apps für iPhone, iPad und Mac, in Swift und SwiftUI.

**Status:** Frühes, noch nicht auf Apple-Geräten getestetes MVP. Nicht als fertigen Mailclient verwenden.

## Quellen und Priorität

1. Funktionale und technische Wahrheit: [Tarle Mail Web](https://github.com/Jure-Tarle/tarle-mail).
2. Desktop-Interaktionsmuster: [Mailflare macOS](https://github.com/hieunc229/mailflare-macos).
3. Apple Human Interface Guidelines für native UI-Entscheidungen.

Ein Monorepo mit zwei Xcode-Targets, einer gemeinsamen SwiftUI-Oberfläche und dem lokalen Swift-Paket TarleMailKit für JMAP. Kalender, Booking, Drive, KI-Assistenz und weitere Tarle-Mail-Funktionen folgen später über die passenden REST-APIs.

### Start auf dem Mac

Voraussetzungen: Xcode mit iOS 18 und macOS 15 SDK sowie [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
swift test --package-path Packages/TarleMailKit
xcodegen generate
open TarleMail.xcodeproj
```

In Xcode eines der Schemes **TarleMailiOS** oder **TarleMailmacOS** auswählen und das Apple Developer Team unter Signing & Capabilities eintragen. Für das Anmelden ein Tarle-Mail-JMAP-App-Passwort in der Weboberfläche erzeugen.

### Heute vorhanden

- SwiftUI-Shell für beide Plattformen mit Navigation, Postfachlisten und Nachrichtendetails.
- JMAP-Session, Mailbox/Get, Email/query, Email/get, Identity/get sowie erster Sendepfad über Entwurf und Submission.
- App-Passwort im Apple Keychain.
- Dokumentation für Architektur, Sicherheit, Skill-Regeln und Feature-Parität.

Noch **nicht** vorhanden: produktiver Offline-Sync, HTML-Rendering, Anhänge, Push, umfassende Suche, Multi-Account, Kalender, Booking und Drive.

### Dokumentation

- [Architektur](docs/ARCHITECTURE.md)
- [Feature-Parität](docs/FEATURE_PARITY.md)
- [API und Authentifizierung](docs/API_INTEGRATION.md)
- [Design](docs/DESIGN.md)
- [Sicherheit](docs/SECURITY.md)
- [Roadmap](docs/ROADMAP.md)
- [Lizenz und Quellen](docs/UPSTREAM_AND_LICENSE.md)

Agent-Skills installieren: `bash scripts/install-skills.sh`. Anforderungen stehen in [AGENTS.md](AGENTS.md).

**Wichtig:** Der initiale Swift-Code wurde neu verfasst. Nicht unbesehen Mailflare-Quellcode importieren. Die macOS-Referenz ist AGPL-3.0, die Lizenz des separat veröffentlichten mailflare-core ist vor Übernahme gesondert zu klären.
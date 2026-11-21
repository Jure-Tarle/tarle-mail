# Architektur

## Ein Repository, zwei native Apps

```
TarleMailiOS + TarleMailmacOS
             |
        Shared SwiftUI
             |
      MailStore / Keychain
             |
        TarleMailKit
             |
     HTTPS / JMAP API
             |
       Tarle Mail Server
       (Cloudflare Worker)
```

`project.yml` erzeugt beide Xcode-Schemes mit XcodeGen. `Sources/iOS` und `Sources/macOS` enthalten die App-Einstiegspunkte. `Sources/Shared` enthält die gemeinsamen nativen Oberflächen. `Packages/TarleMailKit` kapselt JMAP.

## Technische Entscheidungen

- Die Tarle-Mail-Web-App bleibt der Server und die Quelle der Produktfunktionalität, nicht ein Codebaustein der nativen UI.
- **JMAP** für E-Mail-Synchronisierung, Postfächer, Identitäten, Senden und künftige Anhänge.
- **Tarle-Mail-REST-API** für Kalender, Booking, Drive, Regeln, Admin und andere eigene Erweiterungen.
- **SwiftUI** für Screens, Apple Keychain für Credentials, URLSession für Netzwerk.
- Keine direkte Verbindung der App zu Cloudflare D1/R2. Keine Cloudflare-API-Tokens in der App.
- In diesem frühen Stand kein lokaler Offline-Store. Für die spätere produktive Version SQLite und robuste Änderungssynchronisierung einplanen.

## Warum kein unveränderter Upstream-Fork?

`Mailflare/Store/LicenseManager.swift` und `Mailflare/Store/AppUpdater.swift` sind nicht Teil des Tarle-Mail-Produktvertrags. Der Fork hat Paymug-Aktivierung und automatische Upstream-Ersetzung bewusst entfernt. Desktop-Layout und native Bedienung dürfen als Designreferenz dienen, ohne diese Geschäftsregeln zurückzubringen.

Ein möglicher Rust-Core ist optional. `mailflare-core` enthält UniFFI-Bindings und ein iOS-Build-Skript, seine Lizenz muss aber vor dem Import geprüft werden. Deshalb startet das Projekt mit einem eigenständigen Swift-JMAP-Adapter.

## Definition of Done

Jede Funktion benötigt die konkrete Serverroute, Auth-Scope, Fehlerfälle, Tests der Domainlogik und Builds auf beiden Apple-Plattformen.
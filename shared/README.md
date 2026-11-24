# Gemeinsame Facharchitektur

Gemeinsamer Swift-Code beider Apps im Swift Package [TarleMailKit](TarleMailKit/Package.swift) (seit 22.11.2026 umgesetzt). Verbindliche Planung: [Gemeinsame Architektur](../plans/03-gemeinsame-architektur.md).

Module: `TMModel` (Datenmodell), `TMNetworking` (HTTP, Redirect-Schutz), `TMAuth` (Geräteschlüssel, Keychain), `TMServerAPI` (`/api/v1`-Routen), `TMJMAP` (JMAP-Client), `TMStore` (lokaler Cache, GRDB), `TMSync` (Sync-Engine, Outbox), `TMMailContent` (HTML-Bereinigung, Darstellung), `TMPush` (Push-Schlüssel, Entschlüsselung), `TMFeatures` (Feature-Modelle der Oberflächen), `TMDesign` (Farben, Zustände).

Tests: `swift test --package-path shared/TarleMailKit`. Mac und iOS bauen darauf bewusst unterschiedliche native Oberflächen.

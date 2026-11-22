# macOS

Native macOS-27-App (SwiftUI). Plan: [plans/01-macos-app.md](../../plans/01-macos-app.md).

## Stand (22.11.2026)

Umgesetzt: M1 (App-Shell, Szenen, Menüs), M2 (Anmeldung mit Gerätelogin, TOTP, App-Passwort, Konten), M3 (Sidebar, Nachrichtenliste, Leser mit geschütztem WKWebView), M4 (Aktionen, Ordner, Suche, Tastatur, Befehlspalette ⌘K), M5 (Composer-Fenster, Anhänge, Autosave, Senden mit Rückgängig, geplanter Versand). Offen: M6–M9, M11 (siehe Plan).

## Bauen und testen

```bash
scripts/generate-project.sh
xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-macOS -destination 'platform=macOS'
```

UI-Tests liegen im Schema `TarleMail-macOS-UITests` und brauchen den Developer-Modus (`sudo DevToolsSecurity -enable`). Mit dem Startargument `-uiTesting` nutzt ein Debug-Build eine eingebaute Testumgebung ohne Server.

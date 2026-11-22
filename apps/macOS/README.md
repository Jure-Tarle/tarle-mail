# macOS

Native macOS-27-App (SwiftUI). Plan: [plans/01-macos-app.md](../../plans/01-macos-app.md).

## Stand (22.11.2026)

Umgesetzt: M1 (App-Shell, Szenen, Menüs), M2 (Anmeldung mit Gerätelogin, TOTP, App-Passwort, Konten), M3 (Sidebar, Nachrichtenliste, Leser mit geschütztem WKWebView), M4 (Aktionen, Ordner, Suche, Tastatur, Befehlspalette ⌘K), M5 (Composer-Fenster, Anhänge, Autosave, Senden mit Rückgängig, geplanter Versand), M8 (Drive: Browser, Dateiaktionen, Upload/Download, Vorschau, Teilen). Offen: M6, M7, M9, M11 (siehe Plan).

## Bauen und testen

```bash
scripts/generate-project.sh
xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-macOS -destination 'platform=macOS'
```

UI-Tests liegen im Schema `TarleMail-macOS-UITests` und brauchen den Developer-Modus (`sudo DevToolsSecurity -enable`). Mit dem Startargument `-uiTesting` nutzt ein Debug-Build eine eingebaute Testumgebung ohne Server.

## Drive (M8)

Sidebar-Bereich „Drive“ (nur mit Drive-Berechtigung) öffnet die Orte in der Inhaltsspalte (`TarleMail/Drive/`). Hochgeladene Dateien werden nicht kopiert: `UploadAccessStore` behält die Sandbox-Freigabe der gewählten Dateien und Ordner als app-weite Security-Scoped-Bookmarks (Entitlement `files.bookmarks.app-scope`) und öffnet sie nach einem Neustart vor der Warteschlange wieder. Das Ziehen von Zeilen in den Finder liefert die Datei erst beim Ablegen (Transferable mit `FileRepresentation`).

# macOS

Native macOS-27-App (SwiftUI). Plan: [plans/01-macos-app.md](../../plans/01-macos-app.md).

## Stand (22.11.2026)

Umgesetzt: M1 (App-Shell, Szenen, Menüs), M2 (Anmeldung mit Gerätelogin, TOTP, App-Passwort, Konten), M3 (Sidebar, Nachrichtenliste, Leser mit geschütztem WKWebView), M4 (Aktionen, Ordner, Suche, Tastatur, Befehlspalette ⌘K), M5 (Composer-Fenster, Anhänge, Autosave, Senden mit Rückgängig, geplanter Versand), M6 (Extras: Schlummern, Nachverfolgung, Vorlagen, Notizen, Abmelden, Absenderprüfung; Kontakte; Einstellungen), M7 (Offline-Status, Live-Updates, lokale Mitteilungen, Leistungsmessung), M8 (Drive: Browser, Dateiaktionen, Upload/Download, Vorschau, Teilen), M9 (Verwaltung). Offen: APNs-Push (braucht Developer-Mitgliedschaft und B10), M11 (siehe Plan).

## Bauen und testen

```bash
scripts/generate-project.sh
xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-macOS -destination 'platform=macOS'            # Testplan Unit (Standard)
xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-macOS -destination 'platform=macOS' -testPlan E2E   # UI-Tests
```

Der Standardplan `Unit` führt nur die Unit-Tests aus; die UI-Tests (`TarleMailUITests`) laufen mit `-testPlan E2E` (oder `scripts/test-e2e.sh macos`, siehe `docs/contract-tests.md`) und brauchen den Developer-Modus (`sudo DevToolsSecurity -enable`). Mit dem Startargument `-uiTesting` nutzt ein Debug-Build eine eingebaute Testumgebung ohne Server.

## Drive (M8)

Sidebar-Bereich „Drive“ (nur mit Drive-Berechtigung) öffnet die Orte in der Inhaltsspalte (`TarleMail/Drive/`). Hochgeladene Dateien werden nicht kopiert: `UploadAccessStore` behält die Sandbox-Freigabe der gewählten Dateien und Ordner als app-weite Security-Scoped-Bookmarks (Entitlement `files.bookmarks.app-scope`) und öffnet sie nach einem Neustart vor der Warteschlange wieder. Das Ziehen von Zeilen in den Finder liefert die Datei erst beim Ablegen (Transferable mit `FileRepresentation`).

## Offline, Live-Updates, Mitteilungen (M7)

- **Sync-Status (M7.1):** Der Fuß der Sidebar zeigt „Aktualisiert vor 2 Min.“, „Offline – 3 Aktionen ausstehend“ oder den Fehler mit „Wiederholen“ (`Sync/SyncStatusText.swift`, `SyncStatusView.swift`). Die Outbox-Ansicht (`Mail/Sidebar/OutboxView.swift`) bietet Wiederholen und Verwerfen für fehlgeschlagene Einträge. Einstellungen › Speicher setzt die Grenzen je Ordner (Tage und Anzahl, Standard 90 Tage und 5 000) und löscht die lokalen Daten, ohne Anmeldung und Outbox anzutasten (`Sync/LocalData.swift`). Die Grenzen werden nach Sync-Läufen angewendet, höchstens alle 15 Minuten je Konto.
- **Live-Updates (M7.2):** Der `SyncEngine` hält den EventSource je Konto offen und verbindet mit Backoff neu (1 s bis 60 s; Wiederholung von Sync-Läufen 2 s bis 300 s). `LiveUpdatesController` pausiert alle Konten bei Schlaf (`NSWorkspace.willSleepNotification`) und Netzverlust (`NWPathMonitor`) und setzt sie danach mit einem Sync-Lauf fort. Solange die App läuft, hält er App Nap ab.
- **Mitteilungen (M7.3):** Lokale `UNNotification` aus dem Sync (`Notifications/`), je Konto und je Postfach abschaltbar, mit oder ohne Vorschau (Absender, Betreff, Text), Aktionen Antworten (Texteingabe, geht über die Outbox ohne Rückgängig-Frist), Archivieren und Als gelesen; ein Klick öffnet die Unterhaltung. Dock-Badge = Ungelesene in allen Eingängen (abschaltbar). `NotificationLedger` entscheidet über die Nachrichten-ID, wer eine Mail meldet; ein späterer Push-Weg ruft `claim(account:messageID:)` und meldet nie doppelt.
- **Push (APNs) und Notification Service Extension:** nicht gebaut. Beides braucht das Entitlement `aps-environment` und ein Provisioning Profile mit Team, die Extension zusätzlich eine App Group für den Push-Schlüssel (plans/01 M0.1). Ohne Developer-Mitgliedschaft bleibt der lokale Weg. Beim Nachrüsten: `NSApplication.registerForRemoteNotifications`, `TMPush.PushRegistrationClient`, Ziel `apps/macOS/NotificationService/` mit `PreviewDecryptor`; die Nachrichten-ID des Push (`PushPreview.messageId`) muss der JMAP-E-Mail-ID entsprechen, sonst braucht der Ledger eine Abbildung (plans/05 B1).
- **Leistung (M7.4):** `docs/perf/macos.md`.

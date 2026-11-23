# iOS und iPadOS

Native iOS/iPadOS-27-App (SwiftUI) nach [plans/02](../../plans/02-ios-app.md). Das Xcode-Projekt entsteht mit `scripts/generate-project.sh` aus `project.yml`.

## Stand (22.11.2026)

Umgesetzt: I1 (TabView mit Sidebar auf dem iPad, Deep Links, Zustandserhalt), I2 (Anmeldung mit AutoFill, TOTP, App-Passwort, optionale Face-ID-Sperre), I3 (Postfächer, Liste mit Swipe-Aktionen, Konversation mit geschütztem WKWebView), I4 (Bearbeiten-Modus, Ordnerverwaltung, Suche mit Tokens), I5 (Composer, Anhänge, Autosave, Senden mit Rückgängig, geplanter Versand, Share Extension), I6 (Snooze, Follow-ups, Vorlagen, Notizen, Abmelden und Absenderprüfung, Kontakte-Tab, Einstellungen mit Signaturen, Abwesenheit, Regeln, Geräte und Wischaktionen). I8 (Drive: Orte, Ordner, Liste und Raster, Aktionen, Mehrfachauswahl, Upload-Warteschlange, Vorschau, Freigaben). I9 (Administration: Tab für Admins mit Geräteschlüssel; Entsperren mit Passwort und Code, Benutzer, Postfächer und Freigaben, Domains, Routing-Regeln, System für den Primär-Admin). Offen: I7, I10, I11 (siehe Plan).

I6 hängt an den Schlüssel-Scopes: `mail:extras` (Snooze, Follow-ups, Vorlagen, Notizen, Absenderprüfung), `contacts` (Tab Kontakte) und `settings` (serverseitige Einstellungen). Ein App-Passwort-Konto sieht davon nichts; Wischaktionen, Vorschauzeilen, Lese-Markierung und das Standardformat des Verfassens sind lokale Einstellungen und bleiben. Die Debug-Testumgebung (`-uiTesting`) beantwortet diese Routen in `Support/UITesting/FakeExtrasServer.swift`; `-uiDueFollowUp` startet mit einem fälligen Follow-up.

I8 hängt am Scope `drive` und an `driveEnabled` im Profil (`AccountFeatures.drive`); ohne beides gibt es keinen Drive-Tab. Uploads werden vor dem Einreihen in den App-Container kopiert (`DriveUploadFiles` im Kontoordner) und laufen im Prozess (`DriveUploader`, kein Background-`URLSession`): Sie laufen weiter, solange die App lebt; beim Wechsel in den Hintergrund bittet die App das System per `beginBackgroundTask` um Zeit. Was das System stoppt, steht danach als fehlgeschlagen in der Warteschlange, „Erneut versuchen“ sendet nur die fehlenden Teile. Die Debug-Testumgebung beantwortet `/api/v1/drive/**` in `Support/UITesting/FakeDriveServer.swift`; `-uiDriveUploadFile` lässt „Aus Dateien hochladen“ eine kleine Testdatei senden.

I9 hängt an der Rolle `admin` und an einem Geräteschlüssel (`AccountFeatures.admin`); ein App-Passwort-Konto und ein Nicht-Admin sehen den Tab nicht. Der Admin-Token (12 Stunden) liegt nur im Speicher (`AdminContext`). Die Debug-Testumgebung beantwortet die Admin-Routen in `Support/UITesting/FakeAdminServer.swift` und `FakeAdminDomainsServer.swift` (Code `123456`, Passwort `wrong` wird abgelehnt, Passwort `limit` löst 429 aus); `-uiAdmin` meldet den Primär-Admin an, `-uiDelegatedAdmin` einen Admin ohne System-Bereich und ohne Rechte über Admins.

Bekannt: Mit dem Drive-Tab (vier oder mehr Tabs) bleibt die Tab-Leiste über dem Antworten-Knopf stehen, wenn eine Konversation per Deep Link beim Start geöffnet wird (Zustand `toolbarVisibility(.hidden, for: .tabBar)` greift dann nicht, etwa jeder zweite Start). Ein Tippen in die Konversation ist nicht betroffen. Die UI-Tests starten deshalb ohne Drive-Tab, außer sie übergeben `-uiDrive`.

## Bauen und testen

```bash
scripts/generate-project.sh
xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-iOS -destination 'platform=iOS Simulator,OS=latest,name=iPhone 17e'
```

Mit dem Startargument `-uiTesting` nutzt ein Debug-Build eine eingebaute Testumgebung ohne Server.

## Ordner

- `TarleMail/`: die App (Shell, Mail, Reader, Compose, Einstellungen, Support).
- `ShareExtension/`: Share Extension (Text, Links, Bilder, Dateien).
- `Shared/`: Code, den App und Extension beide kompilieren (`SharedHandoff`).
- `TarleMailUITests/`: UI-Tests gegen den eingebauten Fake-Server (`-uiTesting`).

## Share Extension: Übergabeformat

Die Extension schreibt je geteiltem Objekt einen Ordner `Shared/<id>/` in den App-Group-Container `group.<Bundle-Präfix>` (`group.com.tarle.mail`). Darin liegen die kopierten Dateien und zuletzt, atomar, `manifest.json` (`SharedManifest`: `id`, `createdAt`, `title`, `text`, `urls`, `files`). Ein Ordner ohne Manifest gilt als unvollständig und wird ignoriert. Die App liest die Ordner beim Start und wenn sie aktiv wird, öffnet je Objekt einen Composer und löscht den Ordner, sobald die Nachricht gesendet oder verworfen ist.

Die App Group braucht ein Entwicklerkonto: `group.com.tarle.mail` muss einmal für App und Extension angelegt werden (beide `.entitlements` nennen sie). Ohne Team gibt es den Container nicht; dann zeigt die Extension „Teilen ist in diesem Build nicht eingerichtet“, und die App läuft unverändert weiter. Die Extension kopiert Dateien auf die Platte und lädt sie nicht in den Speicher, damit sie unter dem Speicherlimit von Extensions bleibt.

# iOS und iPadOS

Native iOS/iPadOS-27-App (SwiftUI) nach [plans/02](../../plans/02-ios-app.md). Das Xcode-Projekt entsteht mit `scripts/generate-project.sh` aus `project.yml`.

## Stand (22.11.2026)

Umgesetzt: I1 (TabView mit Sidebar auf dem iPad, Deep Links, Zustandserhalt), I2 (Anmeldung mit AutoFill, TOTP, App-Passwort, optionale Face-ID-Sperre), I3 (Postfächer, Liste mit Swipe-Aktionen, Konversation mit geschütztem WKWebView), I4 (Bearbeiten-Modus, Ordnerverwaltung, Suche mit Tokens), I5 (Composer, Anhänge, Autosave, Senden mit Rückgängig, geplanter Versand, Share Extension), I6 (Snooze, Follow-ups, Vorlagen, Notizen, Abmelden und Absenderprüfung, Kontakte-Tab, Einstellungen mit Signaturen, Abwesenheit, Regeln, Geräte und Wischaktionen). I8 (Drive: Orte, Ordner, Liste und Raster, Aktionen, Mehrfachauswahl, Upload-Warteschlange, Vorschau, Freigaben). I9 (Administration: Tab für Admins mit Geräteschlüssel; Entsperren mit Passwort und Code, Benutzer, Postfächer und Freigaben, Domains, Routing-Regeln, System für den Primär-Admin). I7 (Offline, Hintergrund, Mitteilungen; ohne Push-Server, siehe unten). Offen: I10, I11 (siehe Plan).

I6 hängt an den Schlüssel-Scopes: `mail:extras` (Snooze, Follow-ups, Vorlagen, Notizen, Absenderprüfung), `contacts` (Tab Kontakte) und `settings` (serverseitige Einstellungen). Ein App-Passwort-Konto sieht davon nichts; Wischaktionen, Vorschauzeilen, Lese-Markierung und das Standardformat des Verfassens sind lokale Einstellungen und bleiben. Die Debug-Testumgebung (`-uiTesting`) beantwortet diese Routen in `Support/UITesting/FakeExtrasServer.swift`; `-uiDueFollowUp` startet mit einem fälligen Follow-up.

I8 hängt am Scope `drive` und an `driveEnabled` im Profil (`AccountFeatures.drive`); ohne beides gibt es keinen Drive-Tab. Uploads werden vor dem Einreihen in den App-Container kopiert (`DriveUploadFiles` im Kontoordner) und laufen im Prozess (`DriveUploader`, kein Background-`URLSession`): Sie laufen weiter, solange die App lebt; beim Wechsel in den Hintergrund bittet die App das System per `beginBackgroundTask` um Zeit. Was das System stoppt, steht danach als fehlgeschlagen in der Warteschlange, „Erneut versuchen“ sendet nur die fehlenden Teile. Die Debug-Testumgebung beantwortet `/api/v1/drive/**` in `Support/UITesting/FakeDriveServer.swift`; `-uiDriveUploadFile` lässt „Aus Dateien hochladen“ eine kleine Testdatei senden.

I9 hängt an der Rolle `admin` und an einem Geräteschlüssel (`AccountFeatures.admin`); ein App-Passwort-Konto und ein Nicht-Admin sehen den Tab nicht. Der Admin-Token (12 Stunden) liegt nur im Speicher (`AdminContext`). Die Debug-Testumgebung beantwortet die Admin-Routen in `Support/UITesting/FakeAdminServer.swift` und `FakeAdminDomainsServer.swift` (Code `123456`, Passwort `wrong` wird abgelehnt, Passwort `limit` löst 429 aus); `-uiAdmin` meldet den Primär-Admin an, `-uiDelegatedAdmin` einen Admin ohne System-Bereich und ohne Rechte über Admins.

## Bauen und testen

```bash
scripts/generate-project.sh
xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-iOS -destination 'platform=iOS Simulator,OS=latest,name=iPhone 17e'
```

Mit dem Startargument `-uiTesting` nutzt ein Debug-Build eine eingebaute Testumgebung ohne Server.

## Ordner

- `TarleMail/`: die App (Shell, Mail, Reader, Compose, Einstellungen, Support).
- `ShareExtension/`: Share Extension (Text, Links, Bilder, Dateien).
- `Shared/`: Code, den App und Share Extension beide kompilieren (`SharedHandoff`).
- `NotificationService/`: Notification Service Extension (entschlüsselt `mf.enc`).
- `PushShared/`: Code, den App, Notification Service Extension und die Tests teilen (Inhalt der Mitteilung, Deduplizierung, App Group).
- `TarleMailTests/`: Unit-Tests im App-Host (`TarleMail-iOS-Tests`, Swift Testing).
- `TarleMailUITests/`: UI-Tests gegen den eingebauten Fake-Server (`-uiTesting`).

## Share Extension: Übergabeformat

Die Extension schreibt je geteiltem Objekt einen Ordner `Shared/<id>/` in den App-Group-Container `group.<Bundle-Präfix>` (`group.com.tarle.mail`). Darin liegen die kopierten Dateien und zuletzt, atomar, `manifest.json` (`SharedManifest`: `id`, `createdAt`, `title`, `text`, `urls`, `files`). Ein Ordner ohne Manifest gilt als unvollständig und wird ignoriert. Die App liest die Ordner beim Start und wenn sie aktiv wird, öffnet je Objekt einen Composer und löscht den Ordner, sobald die Nachricht gesendet oder verworfen ist.

Die App Group braucht ein Entwicklerkonto: `group.com.tarle.mail` muss einmal für App und Extension angelegt werden (beide `.entitlements` nennen sie). Ohne Team gibt es den Container nicht; dann zeigt die Extension „Teilen ist in diesem Build nicht eingerichtet“, und die App läuft unverändert weiter. Die Extension kopiert Dateien auf die Platte und lädt sie nicht in den Speicher, damit sie unter dem Speicherlimit von Extensions bleibt.

## Offline, Hintergrund und Mitteilungen (I7)

**Offline.** Die Statuszeile unter der Postfachliste (`SyncStatusLine`) zeigt „Aktualisiert um …“ oder „Offline – N ausstehend“ (`N` = wartende und laufende Outbox-Einträge). Einstellungen › Dieses Gerät › Postausgang listet die Einträge mit Wiederholen und Verwerfen für abgelehnte; das Banner über der Liste zeigt wartende und fehlgeschlagene Sendungen. Einstellungen › Speicher: Mails behalten für 7/14/30/90/365 Tage (Standard 30), Mails pro Ordner 500/1 000/2 000/5 000 (Standard 2 000), Anhänge vorab laden (Nie, nur WLAN, WLAN und Mobilfunk), belegter Platz und „Lokale Daten löschen“ mit Rückfrage. `StorageManager` wendet die Grenzen nach jedem Abgleich an (`AccountStore.prune` je Ordner, höchstens alle 10 Minuten, sofort nach einer Änderung); das Löschen entfernt alle Mails, setzt die Sync-Stände zurück (nächster Abgleich ist ein Vollabgleich) und lässt die Outbox unberührt. Der Server wird nie verändert.

**Live-Updates (I7.2).** Jede Szene meldet ihre `scenePhase` an `AppActivity` (`ForegroundTracker`). Sobald keine Szene mehr im Vordergrund ist, stoppt `SyncEngine.stop()` die Verbindung (EventSource, Netz-Listener, Wiederholungen); beim Zurückkehren startet `SyncEngine.start()` neu und gleicht ab. Die Outbox läuft weiter.

**Hintergrundaktualisierung (I7.4).** `BGAppRefreshTask` mit der Kennung `<Bundle-ID>.refresh` (Info.plist `BGTaskSchedulerPermittedIdentifiers`, `UIBackgroundModes` `fetch` und `remote-notification`) wird beim Wechsel in den Hintergrund und nach jedem Lauf neu angefragt, frühestens nach 15 Minuten; das System entscheidet, ob und wann. Ein Lauf macht je Konto einen Delta-Sync und einen Outbox-Durchgang und danach die Nacharbeit (lokale Mitteilung, Badge, Speichergrenzen). Ein Push mit `content-available` startet denselben Lauf, begrenzt auf 20 Sekunden (`AppDelegate`, `AppActivity.handleSilentPush`). Es gibt keine Zusage dauerhafter Synchronisation.

**Mitteilungen (I7.3).** Einstellungen › Mitteilungen: Neue Mails an/aus, Vorschau (Absender und Betreff), Badge am App-Symbol. Beim ersten Öffnen eines Eingangs erklärt die App einmal, wofür Mitteilungen gut sind, und fragt dann erst das System (`NotificationPrompt`). Ohne Push-Server meldet `NewMailNotifier` neue ungelesene Mails aus dem Eingang nach einem Abgleich im Hintergrund als lokale Mitteilung: ungelesen, nach der Merkgrenze des Kontos (der erste Durchgang zieht nur die Linie), nicht von einer eigenen Adresse, nicht bereits gemeldet (`NotifiedMessages`, nach Konto und Nachrichten-ID, auch von der Extension befüllt). Im Vordergrund gibt es kein Banner; die Mails gelten als gesehen. Mehr als fünf neue Mails werden zu einer Sammelmeldung. Die Mitteilung gruppiert nach Postfach (`thread-id`) und hat die Aktionen Antworten (Textfeld), Als gelesen, Archivieren; sie laufen über die Outbox und gehen offline später hinaus. Ein Tipp öffnet die Konversation über den Deep Link `tarlemail://account/<Konto>/mailbox/<Postfach>/email/<Mail>` (`NotificationRouteInbox`, danach `RootView.open`). Das Badge zeigt die Ungelesenen aller Eingänge.

**Push (inaktiv).** `PushRegistrar` fragt bei jedem Start APNs nach dem Token und meldet Token und öffentlichen Schlüssel des Gerätschlüssels (Secure Enclave, sonst Software-Schlüssel, `TMPush`) per `PUT /api/mobile/push`; `deliverable: false` des Servers zeigt die Einstellung als „Am Server aus“. Das alles ist aus, solange der Info.plist-Eintrag `TMPushRegistration` auf `NO` steht: es gibt weder Push-Server (plans/05 B10) noch Developer-Team für den `aps-environment`-Entitlement. Zum Einschalten: `TMPushRegistration` auf `YES`, `aps-environment` in `TarleMail.entitlements`, App Group und Keychain-Gruppe (`$(AppIdentifierPrefix)com.tarle.mail.shared`) mit dem Team anlegen. Die Notification Service Extension (`NotificationService/`) entschlüsselt dann `mf.enc` mit dem Schlüssel aus dem gemeinsamen Keychain und setzt Absender und Betreff; ohne Vorschau, ohne Schlüssel oder bei ungültigem Chiffrat steht dort nur „Neue Nachricht“. Annahme, die B10 bestätigen muss: `messageId` des Push ist die JMAP-Email-ID (plans/05 B1); sonst findet der Tipp die Konversation nicht.

**Debug-Schalter für UI-Tests** (`-uiTesting`): `-uiKeepDefaults` behält die Einstellungen beim Neustart, `-uiNotificationPrompt` zeigt die Erklärung vor dem Mitteilungsdialog, die Einstellungen haben „Go Offline/Online (Test)“.

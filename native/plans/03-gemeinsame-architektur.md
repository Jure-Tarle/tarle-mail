# G. Gemeinsame Architektur, Projektaufbau und Shared-Pakete

**Status:** Bauplan, freigabebereit. Noch kein Code. Umsetzung erst nach gesondertem Auftrag (Gate D in `plans/04-tests-und-release.md`).

**Umsetzungsstand 24.11.2026:** Das Package `shared/TarleMailKit` ist gebaut (S0–S12, Push-Betrieb ausgenommen). Siehe `docs/ROADMAP.md`. Dieser Plan bleibt die Anforderung.

**Grundlage:** Code-Inventar von Tarle Mail Web, Commit `23a2df6100047846dd4869b7db96c5ae6100d324` (lokal `~/VSCode/mail-tarle`), Mailflare macOS `7f9ef24` als Bedienreferenz, Entscheidungen des Projektinhabers vom 22.11.2026.

## 1. Getroffene Entscheidungen

| # | Thema | Entscheidung | Begründung |
| --- | --- | --- | --- |
| E1 | Plattformen | macOS 27 und iOS/iPadOS 27 als Mindestversion, Xcode 27.2 | Nutzerentscheid; neueste SwiftUI-APIs und Liquid Glass ohne Verfügbarkeitsweichen |
| E2 | Verteilung | Nur privat: eigene Geräte, kein App Store | Nutzerentscheid; kein Store-Review, kein Privacy-Nutrition-Label nötig |
| E3 | Sprache | Swift 6 Language Mode, Strict Concurrency `complete` | Datenrennen werden zur Compile-Zeit erkannt |
| E4 | UI | SwiftUI; AppKit/UIKit nur gekapselt, wo SwiftUI nicht reicht (Mail-HTML-WebView, Rich-Text-Editor bei Bedarf) | HIG-konforme native Oberfläche |
| E5 | Projekt | Ein Xcode-Projekt `TarleMail.xcodeproj` im Repo-Root mit ordnersynchronisierten Gruppen, dazu ein lokales Swift Package `shared/TarleMailKit` | Ordnersynchronisation hält `project.pbxproj` stabil, wenn Agenten Dateien anlegen; Geschäftslogik ist ohne App-Target testbar |
| E6 | Mail-Protokoll | JMAP (`/jmap/*`) für alle Kernfunktionen von Mail | Bereits mit Geräteschlüssel nutzbar, durch Cloudflare Access durchgelassen und standardisiert |
| E7 | Weitere Funktionen | Neue, schlüsselauthentifizierte Routen unter `/api/v1/…` im Web-Repo (siehe `plans/05-server-erweiterungen.md`) | Cloudflare Access ist aktiv, `/api/v1` steht bereits auf der Bypass-Liste und verlangt einen API-Schlüssel; Session-Routen sind nativ nicht erreichbar |
| E8 | Anmeldung | Gerätelogin `POST /api/auth/device` mit TOTP/Recovery-Code; Ersatzweg für Passkey-only-Konten: App-Passwort aus der Web-App (dann nur JMAP-Mail, siehe `plans/05` Abschnitt 3); Admin-Zugriff nur über kurzlebiges Admin-Token (B2) | Einziger nativer Login-Weg, der durch Cloudflare Access hindurch funktioniert; langlebiger Schlüssel ohne Admin-Rechte |
| E9 | Persistenz | SQLite über **GRDB.swift** (MIT), FTS5 für die lokale Volltextsuche | SwiftData bietet keine FTS; Mail braucht kontrollierte Migrationen und Batch-Schreibvorgänge |
| E10 | HTML-Mails | Bereinigung mit **SwiftSoup** (MIT) nach Allowlist, danach Anzeige in `WKWebView`: JavaScript aus, CSP, `WKContentRuleList` blockiert jedes Nachladen, bis der Nutzer es freigibt | Zwei unabhängige Schutzschichten |
| E11 | Mailflare Core (Rust) | **Nicht verwenden** | Lizenz ungeklärt (keine LICENSE-Datei), eigene JMAP-Schicht ist überschaubar |
| E12 | Abhängigkeiten | Nur GRDB.swift und SwiftSoup; jede weitere braucht einen Eintrag in diesem Dokument | Kleine Angriffsfläche, wenig Wartung |
| E13 | Tests | Swift Testing für Package und Logik, XCUITest für End-to-End, Vertragstests gegen eine lokale Tarle-Mail-Instanz | Siehe Abschnitt 6 |
| E14 | Push | APNs über die vorhandene Route `PUT /api/mobile/push` mit Ende-zu-Ende-verschlüsselter Vorschau, Entschlüsselung in einer Notification Service Extension | Server implementiert das bereits (`src/lib/push/native.ts`, `native-crypto.ts`) |
| E15 | Kalender und Booking | **Zurückgestellt**, nicht Teil dieser Baupläne | Nutzerentscheid 22.11.2026; Datenmodell bleibt erweiterbar |
| E16 | Verboten | Paymug-Lizenzprüfung, Aktivierung, Upstream-Updater | `AGENTS.md`, `NOTICE.md` des Web-Forks |

## 2. Verifizierte Serverfakten, auf denen die Pläne aufbauen

| Fakt | Beleg im Web-Repo |
| --- | --- |
| Gerätelogin: `{email, password, deviceName}` → Schlüssel `ep_…` oder `{mfaRequired, challengeToken}`; zweiter Schritt `{challengeToken, code, deviceName}`; Antwort `{ok, key, keyId, email, sessionUrl}` | `src/app/api/auth/device/route.ts:28-76` |
| Gerätelogin lehnt Konten ab, die nur Passkeys als zweiten Faktor haben (403 mit Hinweis auf App-Passwort) | `route.ts:48-55` |
| Geräteschlüssel erhält heute nur den Scope `jmap` | `src/lib/auth/device-keys.ts:13-27` |
| Widerruf: `DELETE /api/auth/device` mit dem eigenen Schlüssel | `route.ts:79-85` |
| Schlüssel wird per `Authorization: Bearer` oder `Basic` (Passwort = Schlüssel) angenommen | `src/lib/api/key-auth.ts:43-57` |
| Cloudflare-Access-Bypass: `/jmap`, `/.well-known/jmap`, `/api/v1`, `/api/mobile`, `/api/auth/device`, `/mcp`; **nicht** `/api/auth/login`, `/api/drive`, `/api/accounts`, `/api/admin` | `src/lib/security/access-bypass.ts:26-72` |
| JMAP-Methoden: Mailbox get/query/changes/set, Thread get/changes, Email get/query/changes/set/import, SearchSnippet/get, Identity get/changes/set, EmailSubmission get/query/changes/set. Echt berechnet werden nur `Mailbox/changes`, `Email/changes`, `Thread/changes`; `Identity/changes`, `EmailSubmission/changes` und alle `queryChanges` liefern immer `cannotCalculateChanges`; `Email/copy` und `Email/parse` fehlen | `src/lib/jmap/processor.ts:9-35`, `identities.ts:42,152`, `changes.ts` |
| JMAP-Limits: 32 Aufrufe/Request, 200 Objekte/get, 100 Objekte/set, Query-Limit 250, Upload und Request je 10 MB | `src/lib/jmap/constants.ts:5-13` |
| EventSource unter `/jmap/eventsource`, serverseitig als Polling (`ping` mindestens 10 s, Standard 30 s) | `src/lib/jmap/handler.ts:93-140` |
| Entwurf lässt sich über den `Message-ID`-Headerfilter wiederfinden; darauf baut die idempotente Outbox auf | `src/lib/jmap/emails.ts:351` |
| JMAP-Submission sendet sofort; geplanter Versand, Snooze, Follow-ups, Vorlagen und Notizen gibt es nur über Session-REST | `src/lib/jmap/identities.ts:119`, Routen unter `src/app/api/messages/*` |
| Postfachrechte: `read_only < send_on_behalf < send_as < full_access`; Rollen `user`/`admin`, `isPrimaryAdmin`, delegiert `canManageUsers`, `canManageDomains` | `src/lib/mailboxes/access.ts:9-37`, `src/lib/auth/admin.ts:17-51` |
| Push-Payload: `aps.alert` generisch, `mf:{v, accountId, mailboxId, enc?}`; `enc` = ECDH P-256 + HKDF-SHA256 (Info `mailflare-push-v1`) + AES-256-GCM | `src/lib/push/native.ts:75-88`, `native-crypto.ts` |
| Lokale Testinstanz: `npm run dev` (Port 3000) und `npm run db:seed` (Demo-Konto, nicht in Produktion) | `package.json`, `src/app/api/seed/route.ts` |

## 3. Repository-Layout nach Umsetzung

```text
TarleMail.xcodeproj                 Xcode-Projekt, ordnersynchronisierte Gruppen
Config/
  Base.xcconfig                     Team-ID, Bundle-Präfix, Swift-Einstellungen
  Debug.xcconfig / Release.xcconfig
apps/macOS/
  TarleMail/                        macOS-App-Target (Views, Commands, AppKit-Brücken)
  NotificationService/              macOS Notification Service Extension
  TarleMailUITests/                 XCUITest macOS
apps/iOS/
  TarleMail/                        iOS/iPadOS-App-Target
  NotificationService/              iOS Notification Service Extension
  ShareExtension/                   Teilen in Composer oder Drive (spätere Etappe)
  TarleMailUITests/                 XCUITest iOS
shared/TarleMailKit/
  Package.swift
  Sources/<Modul>/…                 siehe Abschnitt 4
  Tests/<Modul>Tests/…
scripts/
  test-all.sh                       Package- und App-Tests nacheinander
  contract-server.sh                startet die lokale Tarle-Mail-Instanz und seedet sie
```

Ein gemeinsames App-Group- und Keychain-Access-Group-Präfix verbindet App, Notification Service Extension und Share Extension.

## 4. Module von `TarleMailKit`

Abhängigkeiten zeigen nur nach unten. Kein Modul importiert SwiftUI außer `TMDesign` und `TMFeatures`.

| Modul | Verantwortung | Hängt ab von |
| --- | --- | --- |
| `TMModel` | Domänentypen: Account, Mailbox, MailboxRole, MailboxPermission, Identity, EmailSummary, EmailDetail, Thread, Attachment, Draft, OutboxItem, DriveItem, AdminAccount, Domain usw. Reine Werttypen, `Sendable`, `Codable` | – |
| `TMNetworking` | `HTTPClient`-Protokoll, Authentifizierungs-Header, Fehlerabbildung (401/403/429/5xx), Retry mit Backoff nur für idempotente Aufrufe, Redirect-Schutz (Authorization nie an fremde Hosts) | `TMModel` |
| `TMAuth` | Serverprüfung (`/.well-known/jmap`), Gerätelogin mit MFA, App-Passwort-Weg, Keychain-Ablage, Widerruf, Scope-Erkennung | `TMNetworking` |
| `TMJMAP` | JMAP-Session, Methodenaufrufe mit Rückverweisen (`#ids`), Blob-Upload/-Download, EventSource-Client, Abbildung auf `TMModel` | `TMNetworking` |
| `TMServerAPI` | Clients für die neuen `/api/v1`-Routen: Mail-Extras, Einstellungen, Kontakte, Drive, Administration | `TMNetworking` |
| `TMStore` | GRDB-Datenbank je Konto, Migrationen, FTS5-Index, Sync-Zustände, Outbox-Tabelle, Speichergrenzen, Löschen bei Abmeldung | `TMModel` |
| `TMSync` | Sync-Engine (Mailbox/Email/Thread changes), Fenster-Strategie, Outbox-Prozessor mit Idempotenz, Konfliktregeln | `TMJMAP`, `TMStore`, `TMServerAPI` |
| `TMMailContent` | MIME-Teile auswählen, HTML-Bereinigung (SwiftSoup), Zitat-Erkennung, Remote-Bild-Liste, Link-Prüfung, Plaintext-Fallback | `TMModel` |
| `TMPush` | P-256-Schlüssel in der Secure Enclave, Registrierung bei `/api/mobile/push`, Entschlüsselung der Vorschau (von der Extension genutzt) | `TMNetworking` |
| `TMFeatures` | `@Observable`-Feature-Modelle, plattformneutral: AccountsModel, MailboxListModel, MessageListModel, ReaderModel, ComposerModel, SearchModel, DriveModel, AdminModels, SettingsModels | alle oben |
| `TMDesign` | Markenfarben als Asset-Katalog, Typografie-Stile, Zustandsansichten (Laden, Leer, Fehler, Offline, Keine Berechtigung), Avatar | `TMModel` |
| `TMTestSupport` | `URLProtocol`-Stub, JMAP-Fixtures, Fake-Server, In-Memory-Store | alle (nur Testziel) |

**Regel für Plattformcode:** Views, Navigation, Menüs, Gesten, Fenster und Systemintegration liegen in den App-Targets. Gemeinsam sind nur Modelle, Logik und kleine neutrale Bausteine.

## 5. Querschnittsregeln

1. **Server ist Quelle der Wahrheit.** Die lokale Datenbank ist Cache. Mutationen gehen als Outbox-Einträge raus und werden nach Serverbestätigung abgeglichen.
2. **Optimistische UI** für Flags, Lesen, Verschieben und Löschen; bei Ablehnung wird sichtbar zurückgerollt.
3. **Kein Doppelversand.** Senden läuft in zwei Schritten mit persistiertem Fortschritt: erst `Email/set` (Entwurf anlegen, Entwurfs-ID speichern), dann `EmailSubmission/set`. Nach einer unklaren Antwort prüft der Client, ob der Entwurf verschwunden ist (der Server löscht ihn nach erfolgreichem Versand), ob eine Submission existiert oder eine gesendete Mail mit der eigenen `Message-ID` vorliegt, und sendet nur sonst erneut. (Ein einzelner kombinierter Request ist nicht sicher, weil der Server die Client-`Message-ID` bei JSON-Entwürfen bisher nicht speichert, siehe B12.)
4. **Rechte vor Aktionen.** Die UI blendet Aktionen ohne passende Postfachrechte aus oder sperrt sie und erklärt warum. Der Server prüft trotzdem jede Aktion; ein 403 wird als eigener Zustand angezeigt.
5. **Geheimnisse** nur im Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, gemeinsame Access Group). Nie in Logs, Crash-Reports, UserDefaults oder Benachrichtigungen.
6. **Logging** über `os.Logger` mit `privacy: .private` für Inhalte, Adressen und Betreffzeilen.
7. **Lokalisierung:** String Catalogs; Start mit Deutsch und Englisch, weitere Sprachen später aus den Web-Katalogen ableitbar (`public/locales/*.json`, 34 Sprachen).
8. **Barrierefreiheit:** jede Ansicht mit VoiceOver-Labels, Dynamic Type, ausreichendem Kontrast, Reduced Motion; Gesten immer auch als Button oder Menüeintrag.
9. **Design:** Systemfarben und Materialien zuerst; Markenakzent `#0b57d0` hell, `#8ab4f8` dunkel (aus `src/app/globals.css`); Logo aus `public/brand/tarle-mail-mark.svg`.
10. **Skills bei der Umsetzung:** `swiftui-expert-skill`, `apple-hig-skill`, `apple-design` gemäß `AGENTS.md`; offizielle HIG haben Vorrang.

## 6. Test- und Prüfstrategie

| Ebene | Werkzeug | Läuft gegen | Befehl |
| --- | --- | --- | --- |
| Unit | Swift Testing | Fixtures, `URLProtocol`-Stubs | `swift test --package-path shared/TarleMailKit` |
| Vertrag | Swift Testing, nur aktiv mit `TM_CONTRACT_ENV` | lokale Tarle-Mail-Instanz (`scripts/contract-server.sh start`) | `TM_CONTRACT_ENV=$PWD/.contract.env swift test --package-path shared/TarleMailKit --filter Contract` (Details: `docs/contract-tests.md`) |
| App-Logik und Snapshots | XCTest/Swift Testing im App-Target | Fake-Server | `xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-macOS -destination 'platform=macOS'` |
| UI End-to-End | XCUITest | lokale Instanz mit Seed-Daten | gleiches Schema, Testplan `E2E` |
| iOS | wie oben | Simulator | `xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-iOS -destination 'platform=iOS Simulator,name=<iPhone laut xcrun simctl list>'` |
| Server-Erweiterung | `node --test` und Playwright im Web-Repo | Web-Repo | siehe `plans/05-server-erweiterungen.md` |

Ein Paket gilt als fertig, wenn seine Akzeptanzkriterien mit Befehlsausgabe belegt sind und ein unabhängiger Review den Diff gelesen hat.

## 7. Gemeinsame Arbeitspakete (S-Pakete)

Format aller Pakete in den Plänen: **Abhängig von**, **Pfade**, **Umfang**, **Akzeptanz**, **Prüfung**. Ein Paket ist so geschnitten, dass ein Agent es in einem Durchgang umsetzen und prüfen kann.

### S0. Voraussetzungen (manuell, Projektinhaber)

- **Umfang:** Apple-Developer-Mitgliedschaft (für APNs nötig, sonst entfallen Push-Pakete und Builds laufen nach 7 Tagen ab), Team-ID, Bundle-Präfix festlegen (offen, z. B. `com.<team>.tarlemail`), App Group und Keychain Access Group anlegen, APNs-Schlüssel (.p8) erzeugen und als `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_PRIVATE_KEY` am Server hinterlegen.
- **Akzeptanz:** Werte stehen in `Config/Base.xcconfig` (ohne Geheimnisse); der .p8-Schlüssel liegt nur im Server-Secret-Store.

### S1. Projektgerüst

- **Abhängig von:** S0 (Team-ID)
- **Pfade:** `TarleMail.xcodeproj`, `Config/*`, `apps/*/TarleMail/`, `shared/TarleMailKit/Package.swift`, `scripts/test-all.sh`
- **Umfang:** Leere macOS- und iOS-App-Targets, die `TarleMailKit` einbinden; Schemes `TarleMail-macOS` und `TarleMail-iOS`; Swift 6, Strict Concurrency, Warnungen als Fehler im Package; GRDB und SwiftSoup mit fester Version eingebunden; Testpläne `Unit` und `E2E`.
- **Akzeptanz:** 1. Beide Schemes bauen. 2. `swift test` läuft mit einem Platzhaltertest grün. 3. Keine Paymug- oder Updater-Reste. 4. `.gitignore` deckt `DerivedData`, `xcuserdata`, `.DS_Store` ab.
- **Prüfung:** `scripts/test-all.sh`

### S2. Domänenmodell `TMModel`

- **Abhängig von:** S1
- **Pfade:** `shared/TarleMailKit/Sources/TMModel/`, `Tests/TMModelTests/`
- **Umfang:** Typen aus Abschnitt 4; Tarle-spezifische IDs abbilden: Postfach `<mailbox-id>`, Ordner `<mailbox-id>~inbox`, Identität `<mailbox-id>~<email>`; `MailboxPermission` mit Rangordnung und abgeleiteten Fähigkeiten (lesen, senden als, senden im Auftrag, verwalten).
- **Akzeptanz:** 1. Alle Typen `Sendable` und `Codable`. 2. Tests für ID-Zerlegung und Rechteableitung decken alle vier Stufen ab.
- **Prüfung:** `swift test --package-path shared/TarleMailKit --filter TMModelTests`

### S3. Netzwerkschicht `TMNetworking`

- **Abhängig von:** S2
- **Umfang:** `URLSession`-basierter Client, Bearer-Auth, Fehlertypen mit `Retry-After`, Body-Limits, Redirect-Delegate, der Authorization an fremde Hosts entfernt; ephemere Session ohne Cookie-Speicher.
- **Akzeptanz:** 1. Ein Redirect zu einem anderen Host verliert den Authorization-Header (Test). 2. 429 liefert die Wartezeit aus `Retry-After`. 3. Nicht idempotente Requests werden nie automatisch wiederholt.
- **Prüfung:** `swift test … --filter TMNetworkingTests`

### S4. Anmeldung `TMAuth`

- **Abhängig von:** S3, B1 für erweiterte Scopes (ohne B1 nur `jmap`)
- **Umfang:** HTTPS-Serverprüfung über `/.well-known/jmap` (301 auf `/jmap/session`, 401 mit `WWW-Authenticate` gilt als „Server gefunden“); Gerätelogin zweistufig; Erkennung „nur Passkey“ (403) mit Wechsel zum App-Passwort-Weg; Keychain-Speicher je Konto; Abfrage der tatsächlich erteilten Scopes und der Schlüsselart (B1, `GET /api/v1/me`); Admin-Token (B2) nur im Speicher und im Keychain mit Ablaufzeit, nie länger als `expiresAt`. **Abmelden:** Geräteschlüssel → `DELETE /api/auth/device`; App-Passwort (`legacy`, dort liefert `DELETE /api/auth/device` 401) → nur `DELETE /api/mobile/push`, lokale Löschung und Hinweis, das App-Passwort in der Web-App zu widerrufen.
- **Akzeptanz:** 1. Alle Antwortzweige von `/api/auth/device` sind getestet (Erfolg, MFA, falscher Code, 401, 403 deaktiviert, 403 Passkey, 429). 2. Kein Geheimnis landet außerhalb des Keychains (Test über Store-Spy). 3. Vertragstest gegen die B11-Testkonten erfolgreich. 4. Abmelden ist für beide Schlüsselarten getestet.
- **Prüfung:** Unit plus `--filter Contract.Auth`

### S5. JMAP-Client `TMJMAP`

- **Abhängig von:** S3
- **Umfang:** Session laden und cachen; Request-Builder mit Rückverweisen; Methoden aus Abschnitt 2; automatische Aufteilung bei Limits (200 get, 100 set, 250 query, 32 Calls); Blob-Upload bis 10 MB mit klarer Fehlermeldung darüber; EventSource mit Reconnect; Abbildung `Email` → `EmailSummary`/`EmailDetail`.
- **Akzeptanz:** 1. Fixtures aus echten Serverantworten (per Vertragstest aufgezeichnet) werden fehlerfrei gelesen. 2. `cannotCalculateChanges` (Fixtures für `Identity/changes`, `EmailSubmission/changes`, `Email/queryChanges`) und `unknownMethod` führen zu definierten Fehlerfällen statt Absturz. 3. Ein Request über 32 Calls wird aufgeteilt.
- **Prüfung:** Unit plus `--filter Contract.JMAP`

### S6. Lokaler Speicher `TMStore`

- **Abhängig von:** S2
- **Umfang:** Eine Datenbank je Konto im App-Group-Container; Tabellen für Mailboxen, E-Mails (Header, Vorschau, Keywords, Mailbox-Zuordnung), Threads, Körper, Anhangs-Metadaten, Sync-States, Outbox; FTS5 über Absender, Empfänger, Betreff, Vorschau und Text; Migrationen versioniert; Speichergrenze pro Ordner (Standard: letzte 90 Tage oder 5 000 Mails, einstellbar); Dateischutz iOS `completeUntilFirstUserAuthentication`; vollständiges Löschen beim Abmelden.
- **Akzeptanz:** 1. Migrationstest von leer auf aktuelle Version. 2. FTS-Suche findet Umlaute und Präfixe. 3. Abmelden hinterlässt keine Datei des Kontos (Test).
- **Prüfung:** `--filter TMStoreTests`

### S7. Sync-Engine `TMSync`

- **Abhängig von:** S5, S6
- **Umfang:** Erstsync (Mailboxen, Identitäten, neueste Seite je Ordner), Delta über `Mailbox/changes`, `Email/changes`, `Thread/changes`; da `Email/queryChanges` nicht berechenbar ist: bei Änderungen die oberste Seite der sichtbaren Liste neu abfragen und mit dem Cache zusammenführen; Nachladen älterer Seiten auf Anforderung; Identitäten bei jedem Sync vollständig per `Identity/get` neu laden (`Identity/changes` ist nicht berechenbar), ebenso `GET /api/v1/me` für Rechte und Scopes; Zustandsautomat `idle → syncing → upToDate | offline | authFailed | error`; Auslöser: App-Start, EventSource-State-Change, Push, Pull-to-Refresh, Netzwechsel.
- **Akzeptanz:** 1. Ein simulierter Serverwechsel von State A nach B ergibt den gleichen Cache wie ein Vollsync (Eigenschaftstest). 2. `cannotCalculateChanges` bei `Email/changes` löst einen kontrollierten Resync aus. 3. Ein entzogenes Senderecht verschwindet nach dem nächsten Sync aus der Identitätsauswahl. 4. 401 führt zu `authFailed`, nie zu einer Endlosschleife.
- **Prüfung:** `--filter TMSyncTests`

### S8. Outbox und Versand

- **Abhängig von:** S7
- **Umfang:** Outbox-Einträge für Keywords, Verschieben, Löschen, Entwurf speichern, Senden; Versand in zwei Schritten (Regel 3 in Abschnitt 5): `Email/set` (Entwurf im Drafts-Ordner der gewählten Identität), Entwurfs-ID persistieren, dann `EmailSubmission/set`; der Server ignoriert `onSuccessUpdateEmail` und löscht den Entwurf selbst; Rückgängig-Senden als lokale Verzögerung (Standard 10 s, einstellbar 0–30 s), bevor der Request rausgeht; Wiederaufnahme nach Absturz oder Neustart; Idempotenzprüfung nach Timeout (Abschnitt 5, Regel 3).
- **Akzeptanz:** 1. Test „Timeout nach erfolgreicher Submission“ sendet nicht doppelt. 2. Test „Absturz während der Verzögerung“ setzt korrekt fort oder bricht nach Nutzerwunsch ab. 3. Rechte: `read_only`-Postfach kann nicht senden (Client-Prüfung plus Server-403-Abbildung).
- **Prüfung:** `--filter TMSyncTests.Outbox` plus `--filter Contract.Send`

### S9. Mail-Inhalt `TMMailContent`

- **Abhängig von:** S2
- **Umfang:** Auswahl `text/html` vor `text/plain`, SwiftSoup-Allowlist (keine Scripts, Formulare, Event-Handler, `javascript:`-URLs, externen Stylesheets), Liste der Remote-Ressourcen, Tracking-Pixel-Erkennung, Zitatblöcke einklappbar, Linkziel-Anzeige, Inline-Bilder über `cid:` auf lokale Blobs; Remote-Bilder werden nach Freigabe über den Server-Proxy (B4 `GET /api/v1/remote-images`) geladen, nie direkt. **Navigationsregel für die WebView** (umgesetzt in M3.3/I3.3): jede Navigation im WebView wird abgebrochen; `http(s):` öffnet nach Anzeige des echten Ziels im Standardbrowser, `mailto:` öffnet den Composer, `tel:` nur auf iOS mit Rückfrage, `file:`, `javascript:`, `data:` und alle anderen Schemata werden verworfen.
- **Akzeptanz:** 1. Testkorpus mit bekannten XSS- und Tracking-Mustern wird vollständig entschärft. 2. Remote-Bilder werden nur nach Freigabe und nur über den Proxy geladen (Status-Flag im Ergebnis). 3. Die Schema-Entscheidung der Navigationsregel ist als reine Funktion getestet.
- **Prüfung:** `--filter TMMailContentTests`

### S10. Push-Grundlage `TMPush`

- **Abhängig von:** S3, S0 (APNs am Server)
- **Umfang:** P-256-Schlüsselpaar in der Secure Enclave mit Keychain-Zugriff für die Extension; `PUT /api/mobile/push` mit `platform: "apns"`, Token, `environment` (Debug `sandbox`, Release `production`), `topic` = Bundle-ID, `publicKey` (65 Byte, Base64), `previews`, `accountRef`; Entschlüsselung `mf.enc` (ECDH, HKDF-SHA256 Info `mailflare-push-v1`, AES-256-GCM); Abmelden über `DELETE /api/mobile/push`.
- **Akzeptanz:** 1. Ein vom Server-Code erzeugter Testvektor (aus `native-crypto.ts` per Node-Skript) wird korrekt entschlüsselt. 2. Ohne `enc` zeigt die Extension nur den generischen Text.
- **Prüfung:** `--filter TMPushTests`

### S11. Server-API-Clients `TMServerAPI` (ein Teilpaket je B-Paket)

| Teilpaket | Abhängig von | Pfade | Inhalt |
| --- | --- | --- | --- |
| S11.me | S3, B1, B2 | `Sources/TMServerAPI/Me/` | `GET /api/v1/me`, Admin-Token, Step-up |
| S11.extras | S3, B3 | `…/MailExtras/` | Snooze, geplant, Follow-ups, Vorlagen, Notizen, Abmelden, Absenderprüfung, Zähler |
| S11.settings | S3, B4 | `…/Settings/` | Einstellungen, Anhang-Richtlinie, Bild-Proxy |
| S11.contacts | S3, B5 | `…/Contacts/` | Kontakte und Sperrliste |
| S11.drive | S3, B6 | `…/Drive/` | Drive inklusive Teil-Upload mit Fortsetzung |
| S11.admin.users | S11.me, B7 | `…/Admin/Users/` | Konten, Postfächer, Freigaben, Aliase |
| S11.admin.domains | S11.me, B8 | `…/Admin/Domains/` | Domains, DNS, Routing |
| S11.admin.system | S11.me, B9 | `…/Admin/System/` | System, Audit, Webhooks, Backups |

- **Akzeptanz je Teilpaket:** Für jede Route ein Vertragstest mit Erfolg, 401, 403 und Validierungsfehler gegen die B11-Testdaten.
- **Prüfung:** `TM_CONTRACT_SERVER=http://localhost:3000 swift test --package-path shared/TarleMailKit --filter Contract.<Teilpaket>`

### S12. Feature-Modelle und Design-Bausteine (drei Teilpakete)

| Teilpaket | Abhängig von | Inhalt |
| --- | --- | --- |
| S12a Kern | S4–S9 | `TMDesign`-Zustandsansichten und Farben; `TMFeatures`: AccountsModel, MailboxListModel, MessageListModel, ReaderModel, ComposerModel, SearchModel; Vorschau-Daten. Keine B-Abhängigkeit (Extras werden über Protokolle eingehängt und bleiben bis S11 leer) |
| S12b Drive | S12a, S11.drive | DriveModel, UploadQueueModel |
| S12c Verwaltung | S12a, S11.admin.* | Admin-Modelle je Bereich |

- **Akzeptanz je Teilpaket:** Jedes Modell hat Tests für Laden, Leer, Fehler, Offline und fehlende Berechtigung.
- **Prüfung:** `swift test --package-path shared/TarleMailKit --filter TMFeaturesTests`

## 8. Reihenfolge und Parallelität

```text
S0 → S1 → S2 ─┬─ S3 ─┬─ S4
              │      ├─ S5 ─┐
              │      ├─ S10 │
              │      └─ S11 (je B-Paket)
              ├─ S6 ────────┼─ S7 → S8
              └─ S9         │
                            └─ S12a ─┬─ S12b (nach S11.drive)
                                     └─ S12c (nach S11.admin.*)
```

S3, S6 und S9 können parallel laufen (keine gemeinsamen Dateien). macOS-Etappen beginnen nach S5–S7 und S12a; iOS-Etappen nutzen dieselben Pakete und starten nach der macOS-Etappe M3 (siehe `plans/02-ios-app.md`). Gesamtreihenfolge über alle Pläne: README, Abschnitt „Umsetzungsreihenfolge“.

## 9. Offene Punkte

| Punkt | Wer entscheidet | Bis wann |
| --- | --- | --- |
| Bundle-Präfix und Team-ID | Projektinhaber | vor S1 |
| Bezahlte Developer-Mitgliedschaft vorhanden? Ohne sie entfallen S10, B10, M7.3 (nur lokaler Fallback) und I7.3 | Projektinhaber | vor S10 |
| Standardgrenzen des Offline-Caches | Review nach M7 | vor I5 |
| Weitere Sprachen über Deutsch/Englisch hinaus | Projektinhaber | vor Release |

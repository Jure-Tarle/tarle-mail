# I. Bauplan Tarle Mail für iPhone und iPad

**Status:** Bauplan mit agententauglichen Arbeitspaketen. Kein Code in dieser Phase. Umsetzung erst nach Gate D (`plans/04-tests-und-release.md`).

**Umsetzungsstand 24.11.2026:** I1–I9 sind gebaut (I7 ohne Push); I0.3 liegt als Strukturübersicht mit HIG-Prüfung vor (`docs/reference/ios/README.md`); I11 ist begonnen (`docs/qa/ios/`, `docs/perf/ios.md` ohne Messwerte); I10 ist nicht begonnen. Siehe `docs/ROADMAP.md`. Dieser Plan bleibt die Anforderung.

**Bezug:** Gemeinsame Architektur und S-Pakete in `plans/03-gemeinsame-architektur.md`, Server-Erweiterungen in `plans/05-server-erweiterungen.md`, Funktionsmodell aus `plans/01-macos-app.md`.

## 1. Zielbild und Ableitungsregel

Eine native iOS/iPadOS-27-App mit **demselben Funktionsumfang wie die macOS-App**: Mail mit allen Tarle-Funktionen, Drive und Administration. Kalender und Booking sind zurückgestellt.

Die App teilt mit macOS das gesamte Package `TarleMailKit` (Modelle, JMAP, Sync, Outbox, Server-APIs, Feature-Modelle). **Eigenständig** sind Navigation, Views, Gesten, Composer-Darstellung, Hintergrundbetrieb, Benachrichtigungen und Systemintegration. Mac-Views werden nicht verkleinert übernommen.

| Gleich wie macOS | iOS-eigen |
| --- | --- |
| Konten, Scopes, Rechte, Identitäten | Tab-Navigation, Navigation Stacks, Sheets |
| Sync-Regeln, Outbox, Idempotenz, Konfliktregeln | Hintergrund nur im iOS-Rahmen (Push, Background Refresh) |
| Suche (Syntax und Ergebnisse) | Suche als eigener Tab mit Tokens und Bereichen |
| Mail-Funktionen, Drive, Administration | Swipe-Aktionen, Kontextmenüs mit Vorschau, Bearbeiten-Modus |
| Sicherheitsregeln | Optionale Face-ID-/Touch-ID-Sperre, Dateischutz |
| Feature-Modelle aus `TMFeatures` | Photos Picker, Files, Share Sheet, Share Extension, Dokumentenscanner |

## 2. Informationsarchitektur

`TabView` mit `.tabViewStyle(.sidebarAdaptable)`: auf dem iPhone eine Tab-Leiste, auf dem iPad eine einklappbare Sidebar.

| Tab | iPhone | iPad |
| --- | --- | --- |
| **Mail** | `NavigationStack`: Postfächer (Favoriten, je Postfach die Ordner, geteilte mit Rechte-Symbol) → Nachrichtenliste → Konversation | `NavigationSplitView` dreispaltig wie macOS |
| **Drive** | Stack: Bereiche (Meine Dateien, Freigegeben, Anhänge, Papierkorb) → Ordner → Vorschau | zweispaltig: Ordner/Liste + Vorschau |
| **Kontakte** | Liste → Detail | zweispaltig |
| **Verwaltung** | nur bei Admin-Scope: Bereiche → Liste → Formular | zweispaltig |
| **Suche** (`Tab(role: .search)`) | Suchfeld mit Tokens, Bereich „Dieser Ordner / Alle“ | gleich, Ergebnisse im Split |

Einstellungen liegen hinter dem Konto-Button in der Navigationsleiste der Postfachübersicht (Sheet), Konto-Wechsel ebenso. Neue E-Mail über einen festen Button unten rechts in Mail (Toolbar `bottomBar`) auf dem iPhone und in der Toolbar auf dem iPad.

**Deep Links** (`tarlemail://`, intern per `NavigationPath`): `account/<id>/mailbox/<id>`, `…/email/<id>`, `compose?to=`, `drive/item/<id>`. Quellen: Push, Share Extension, `mailto:`-Links (App als Mail-Handler nur, wenn iOS das für die private Installation zulässt; sonst offen), Handoff von macOS (`NSUserActivity` für geöffnete Nachricht und Entwurf).

**Zustandserhalt:** Ausgewählter Tab, Navigationspfad, Scrollposition der Liste und Suchanfrage überleben App-Wechsel und Neustart (`@SceneStorage`, serialisierter Pfad).

## 3. Etappen und Arbeitspakete

Format: **Abhängig von**, **Pfade**, **Umfang**, **Akzeptanz**, **Prüfung**. App-Code unter `apps/iOS/TarleMail/`.

Standardprüfungen:
- `swift test --package-path shared/TarleMailKit`
- `xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-iOS -destination 'platform=iOS Simulator,name=<iPhone laut xcrun simctl list>' -testPlan Unit`
- iPad-Lauf mit einem iPad-Simulator, E2E mit `-testPlan E2E` gegen `scripts/contract-server.sh`

**Startbedingung:** macOS-Etappe M3 abgeschlossen, d. h. S1–S9, S12a, B11 und S11.extras/S11.settings (B3, B4) stabil.

### I0. Ableitung und Vorbereitung

| Paket | Inhalt | Akzeptanz |
| --- | --- | --- |
| I0.1 | Mobile Funktionsmatrix: jede macOS-Funktion aus `plans/01` mit iOS-Einstieg, Häufigkeit und Abweichung; Ergebnis als Spalte in `docs/FEATURE_PARITY.md` | Keine macOS-Funktion ohne iOS-Zuordnung oder begründete Abweichung |
| I0.2 | iOS-Bundle-ID `<präfix>.ios`, gleiche App Group und Keychain Group wie macOS; APNs-Entitlement | Profile in Xcode gültig |
| I0.3 | Wireframes für iPhone (klein und groß) und iPad aller Tabs in `docs/reference/ios/` | HIG-Review mit `apple-hig-skill` dokumentiert |
| I0.4 | Testumgebung: `scripts/contract-server.sh` mit B11-Testdaten auch für iOS-E2E; Simulator erreicht `localhost:3000` direkt | E2E-Smoke-Test meldet sich mit einem B11-Konto an |

### I1. Gerüst und App-Shell

- **Abhängig von:** S1, I0
- **Pfade:** `apps/iOS/TarleMail/App/`, `…/Shell/`, `…/Routing/`
- **Umfang:** `@main`-App mit `WindowGroup` (mehrere Szenen auf dem iPad), `TabView` wie Abschnitt 2, Router für Deep Links, Dependency-Container aus dem Package, Zustandsansichten aus `TMDesign`, Szenenwiederherstellung.
- **Akzeptanz:** 1. Alle Tabs erscheinen auf iPhone und iPad korrekt (Screenshot-Test). 2. Ein Deep Link öffnet den richtigen Tab und Pfad aus kaltem Start. 3. VoiceOver-Reihenfolge stimmt.

### I2. Anmeldung, Konten, Sperre

- **Abhängig von:** S4, B1
- **I2.1 Onboarding:** gleiche Schritte und Zustände wie M2.1, als Vollbild-Flow; Passwort-AutoFill (`textContentType(.username/.password)`), Code-AutoFill (`.oneTimeCode`); Gerätename Standard „iPhone von …“ aus `UIDevice.name` (bei iOS-Einschränkung frei wählbar); Link „App-Passwort erstellen“ öffnet Safari.
- **I2.2 Konten:** Kontoliste im Einstellungen-Sheet; Abmelden wie M2.2 (Unterschied Geräteschlüssel/App-Passwort nach S4) inklusive `DELETE /api/mobile/push`; App-Passwort-Konten ohne Tabs Drive, Kontakte, Verwaltung und ohne Extras, mit Erklärung; Neuinstallation: Keychain-Reste beim ersten Start erkennen und entweder übernehmen (wenn gültig) oder entfernen.
- **I2.3 App-Sperre (optional):** Face ID/Touch ID beim Öffnen und nach einstellbarer Zeit im Hintergrund (`LocalAuthentication`); Schutzbild im App-Umschalter.
- **I2.4 Rechte und Postfächer:** wie M2.3.
- **Akzeptanz:** wie M2; zusätzlich: Ein Push nach dem Abmelden wird nicht mehr zugestellt (Server-Abmeldung belegt).

### I3. Mail lesen

- **Abhängig von:** S5–S7, S9, I2, S11.extras (B3), S11.settings (B4); „In Drive speichern“ erst ab S11.drive (B6)
- **Pfade:** `apps/iOS/TarleMail/Mail/Mailboxes/`, `…/Mail/List/`, `…/Reader/`
- **I3.1 Postfachübersicht:** Favoriten (Alle Eingänge, Markiert, Snoozed, Geplant, Entwürfe, Gesendet), Postfächer mit Ordnern, Ungelesen-Zähler, Bearbeiten zum Ein-/Ausblenden und Umsortieren von Favoriten.
- **I3.2 Nachrichtenliste:** große Zeilen (Absender, Betreff, Vorschau 0–3 Zeilen, Zeit, Indikatoren, Avatar/BIMI); Swipe-Aktionen führend und nachfolgend, in den Einstellungen belegbar (Standard: rechts Archiv, links Gelesen; Löschen und Snooze im Vollswipe-Menü); Kontextmenü mit Vorschau; Pull-to-Refresh; Nachladen beim Scrollen; Hinweis-Pille „Neue Nachrichten“ statt Springen; Offline-Banner.
- **I3.3 Konversation:** aufklappbare Nachrichten, Header kompakt mit Aufklappen, HTML über `TMMailContent` und `WKWebView` (UIViewRepresentable, gleiche Schutzregeln und Navigationsregel wie M3.3, Remote-Bilder nur über den Proxy), Banner für externe Inhalte, Linkvorschau beim langen Drücken, Anhänge mit `QLPreviewController`, Teilen, „In Dateien sichern“, „In Drive speichern“; Toolbar unten: Archiv, Löschen, Verschieben, Antworten-Menü, Mehr; Wischen zur nächsten/vorherigen Konversation.
- **Akzeptanz:** 1. Gesten haben sichtbare Alternativen und VoiceOver-Aktionen (`accessibilityActions`). 2. 10 000 Mails scrollen ohne Hänger auf dem kleinsten unterstützten iPhone. 3. Keine Netzlast für blockierte Inhalte.

### I4. Organisieren und Suche

- **Abhängig von:** I3, S11.settings (B4)
- **Pfade:** `apps/iOS/TarleMail/Mail/Actions/`, `…/Search/`
- **I4.1 Bearbeiten-Modus:** Mehrfachauswahl mit Leiste (Archiv, Löschen, Verschieben, Markieren, Gelesen); Verschieben als Sheet mit Ordnerbaum; Rückgängig per Toast und Schütteln.
- **I4.2 Ordnerverwaltung:** wie M4.2 in einem Bearbeiten-Bildschirm.
- **I4.3 Suche:** gleicher Parser wie M4.3; Tokens über Vorschläge (`searchSuggestions`: Von, An, Hat Anhang, Ungelesen, Markiert, Zeitraum); Bereich per `searchScopes`; lokale Treffer sofort, Servertreffer nachgeladen; letzte Suchen.
- **Akzeptanz:** wie M4.1 und M4.3; jede Aktion mit Rechteprüfung.

### I5. Verfassen und Versand

- **Abhängig von:** S8, I3, S11.extras (B3), S11.settings (B4), S11.contacts (B5); Drive-Link erst ab S11.drive (B6)
- **Pfade:** `apps/iOS/TarleMail/Compose/`, `apps/iOS/ShareExtension/`
- **I5.1 Composer:** Sheet mit großem Detent auf dem iPhone (Wischen nach unten fragt bei Inhalt: Entwurf sichern/Löschen), eigenes Fenster auf dem iPad (`openWindow`); Absender, An/Cc/Bcc (Cc/Bcc eingeklappt), Empfänger-Chips mit Vervollständigung, Betreff, Rich-Text-Editor mit Formatierung über die Tastatur-Toolbar, Signatur automatisch.
- **I5.2 Anhänge:** Photos Picker, Dateien (`fileImporter`), Kamera, Dokumentenscanner (VisionKit), Einfügen; Größenregeln wie M5.2 inklusive Drive-Link.
- **I5.3 Entwürfe und Unterbrechung:** Autosave bei jeder Pause und beim Wechsel in den Hintergrund (`scenePhase`); Wiederherstellung nach Beenden durch das System; Konfliktregel wie M5.3.
- **I5.4 Versand:** Rückgängig-Toast während der Verzögerung; Senden läuft weiter, wenn die App in den Hintergrund geht (`beginBackgroundTask` bis zum Abschluss der Submission, danach Outbox-Fortsetzung); Vorlagen; geplanter Versand mit Datumsauswahl.
- **I5.5 Share Extension:** Texte, Links, Bilder und Dateien aus anderen Apps als neue E-Mail oder als Drive-Upload; schreibt einen Entwurf bzw. Upload-Auftrag in die App Group, die App übernimmt beim nächsten Start (`apps/iOS/ShareExtension/`).
- **Akzeptanz:** 1. Entwurf überlebt App-Beenden durch das System (UI-Test mit `XCUIApplication.terminate()`). 2. Kein Doppelversand bei Netzwechsel WLAN → Mobilfunk während des Sendens. 3. Share Extension bleibt unter dem Speicherlimit von Extensions.

### I6. Tarle-spezifische Mailfunktionen und Einstellungen

- **Abhängig von:** S11.extras, S11.settings, S11.contacts (B3, B4, B5), I4, I5
- **Pfade:** `apps/iOS/TarleMail/Mail/Extras/`, `…/Contacts/`, `…/Settings/`

| Paket | Funktion | iOS-Einstieg |
| --- | --- | --- |
| I6.1 | Snooze | Swipe-Aktion und Konversations-Menü, Sheet mit Vorschlägen und Datumsauswahl |
| I6.2 | Follow-ups | Composer-Menü, Konversations-Menü; fällige Follow-ups als Abschnitt oben in Alle Eingänge |
| I6.3 | Vorlagen | Composer-Toolbar; Verwaltung in Einstellungen |
| I6.4 | Notizen | Abschnitt am Ende der Konversation |
| I6.5 | Abmelden, Absenderprüfung, Spam-Score | Header-Button und Info-Sheet am Absender |
| I6.6 | Kontakte | Tab „Kontakte“ mit Bearbeiten und Sperren |
| I6.7 | Einstellungen (gleiche Inhalte wie M6.7, als gruppierte Formulare); Swipe-Belegung; Sicherheitsthemen als Link ins Web | Einstellungen-Sheet |

**Akzeptanz je Paket:** wie M6; Bedienung einhändig erreichbar (primäre Aktionen in der unteren Bildschirmhälfte).

### I7. Offline, Hintergrund und Push

- **Abhängig von:** S7, S8, S10, B10
- **Pfade:** `apps/iOS/TarleMail/Background/`, `apps/iOS/NotificationService/`
- **I7.1 Offline:** wie M7.1 (Offline-Testkatalog `plans/04` Q6); Outbox im Einstellungen-Sheet und als Banner bei ausstehenden Aktionen; Speichergrenzen kleiner als macOS (Standard 30 Tage oder 2 000 Mails je Ordner, einstellbar); WLAN-only für Anhänge-Vorabladen einstellbar.
- **I7.2 Live-Updates:** EventSource nur im Vordergrund; beim Wechsel in den Hintergrund trennen.
- **I7.3 Push:** Registrierung nach der ersten Anmeldung im sinnvollen Moment (nach dem ersten Öffnen des Eingangs, mit Vorab-Erklärung); Notification Service Extension (`apps/iOS/NotificationService/`) entschlüsselt `mf.enc` mit dem Secure-Enclave-Schlüssel aus `TMPush` und setzt Absender und Betreff; ohne Vorschau-Freigabe nur „Neue Nachricht“; Gruppierung per `thread-id` (Postfach); Aktionen Archivieren, Als gelesen, Antworten (Textantwort direkt aus der Mitteilung über die Outbox); Tippen öffnet die Konversation per Deep Link; Badge = Ungelesen in Eingängen; Token-Rotation bei jedem Start abgleichen.
- **I7.4 Hintergrundaktualisierung:** `BGAppRefreshTask` für Delta-Sync und Outbox-Abarbeitung; keine Zusage dauerhafter Synchronisation; Push mit `content-available` stößt ebenfalls einen kurzen Sync an.
- **Akzeptanz:** 1. Push-Testvektor wird in der Extension entschlüsselt (Unit) und auf dem Gerät angezeigt (manuell, Beleg Screenshot). 2. Keine doppelte Mitteilung bei Push plus Hintergrund-Sync. 3. Sperrbildschirm zeigt bei deaktivierter Vorschau keinen Inhalt.

### I8. Drive

- **Abhängig von:** S11.drive (B6), S12b
- **Pfade:** `apps/iOS/TarleMail/Drive/`
- **I8.1 Browser:** Liste und Raster umschaltbar, Sortierung, Suche, Typfilter, Speicheranzeige; Bereiche wie M8.1.
- **I8.2 Aktionen:** Kontextmenü und Swipe: Umbenennen, Verschieben (Ordner-Sheet), Teilen, Papierkorb, Wiederherstellen, endgültig löschen; Bearbeiten-Modus für Mehrfachauswahl.
- **I8.3 Upload und Download:** aus Dateien, Fotos, Kamera und Share Extension; 64-MiB-Teile als Hintergrund-Uploads (`URLSession` mit Background-Konfiguration), Fortsetzen nach App-Beenden; Download in den App-Cache mit „In Dateien sichern“ und Share Sheet; Hinweis bei Mobilfunk für große Dateien.
- **I8.4 Vorschau und Freigaben:** `QLPreviewController`; Freigabe an Nutzer, öffentlicher Link mit Teilen-Sheet und Hinweis „ohne Ablaufdatum“.
- **Optional später (I10):** File Provider Extension, damit Drive direkt in der Dateien-App erscheint.
- **Akzeptanz:** 1. Upload 1 GiB läuft im Hintergrund weiter und schließt ab. 2. Rechte steuern Aktionen korrekt. 3. Quota-Fehler verständlich.

### I9. Administration

- **Abhängig von:** S11.admin.* (B2, B7, B8, B9), S12c
- **Pfade:** `apps/iOS/TarleMail/Admin/`
- **Umfang:** Entsperren mit Passwort und TOTP-Code (Admin-Token, B2) wie M9, zusätzlich optional mit Face ID vor dem Code-Sheet; gleiche Funktionen wie M9.1–M9.4, mobil aufbereitet: Listen mit Suche und Filtern, Detail als gruppiertes Formular, Anlegen als Sheet, Step-up als kompaktes Code-Sheet, Diagramme mit Swift Charts in voller Breite, Audit-Log als Liste mit Filter-Sheet. Destruktive Aktionen mit Bestätigungsdialog, der den Objektnamen nennt. Web-only-Punkte wie M9 als Link.
- **Akzeptanz:** wie M9; zusätzlich: alle Formulare mit Dynamic Type bis AX5 bedienbar.

### I10. Systemintegration (optional, nach I1–I9)

| Paket | Inhalt |
| --- | --- |
| I10.1 | Handoff zwischen Mac und iPhone für geöffnete Nachricht und Entwurf |
| I10.2 | App Intents: „Neue E-Mail an …“, „Ungelesene anzeigen“, Kurzbefehle-Unterstützung |
| I10.3 | Widget „Ungelesen“ und Steuerelement „Neue E-Mail“ |
| I10.4 | File Provider Extension für Drive |

### I11. Qualität und private Installation

- **Pfade:** `docs/qa/ios/` (Prüfprotokolle), Korrekturen in den jeweiligen App-Ordnern
- **I11.1 Gerätematrix:** kleinstes und größtes unterstütztes iPhone, ein iPad mit Split View und Stage Manager, Hoch- und Querformat, Hardware-Tastatur am iPad (Kurzbefehle wie macOS über `keyboardShortcut`).
- **I11.2 Barrierefreiheit:** VoiceOver, Dynamic Type bis AX5, Kontrast, Reduced Motion, Touch-Ziele ≥ 44 pt, Gesten-Alternativen.
- **I11.3 Lokalisierung:** Deutsch und Englisch, lange deutsche Texte geprüft.
- **I11.4 Energie und Daten:** Hintergrundaufwand und Mobilfunknutzung mit Instruments (Energy Log) gemessen, dokumentiert in `docs/perf/ios.md`.
- **I11.5 Installation:** Build über Xcode auf eigene Geräte mit dem eigenen Team (bezahlte Mitgliedschaft: Profil 1 Jahr gültig, Push möglich; kostenloses Team: 7 Tage, kein Push); Testflight ist optional und nicht vorausgesetzt.
- **Akzeptanz:** Release-Checkliste iOS/iPadOS in `plans/04` (Q7) vollständig mit Belegen.

## 4. Reihenfolge und Parallelität

```text
(macOS M3 fertig) → I0 → I1 → I2 → I3 → I4 ─┬─ I5 → I6 → I7 → I11
                                              ├─ I8   (B6, S12b)
                                              └─ I9   (B2, B7–B9, S12c)
I10 optional nach I9
```

I8 und I9 berühren getrennte Ordner (`…/Drive/`, `…/Admin/`) und können parallel zu I5–I7 laufen. Änderungen an `TarleMailKit`, die iOS braucht, werden als eigenes S-Paket geschnitten und vor dem iOS-Paket gemergt, damit macOS nicht bricht.

## 5. Bewusste Plattformunterschiede

| Thema | macOS | iOS/iPadOS | Grund |
| --- | --- | --- | --- |
| Live-Updates | EventSource dauerhaft | nur Vordergrund, sonst Push und Background Refresh | iOS-Hintergrundregeln |
| Composer | eigenes Fenster | Sheet (iPhone), Fenster (iPad) | Bildschirmgröße |
| Mehrfachauswahl | ⌘/⇧-Klick | Bearbeiten-Modus, Zwei-Finger-Wischen | Eingabemethode |
| Kürzel | Menü und optional Web-Einzeltasten | nur mit Hardware-Tastatur | Eingabemethode |
| Offline-Standardgrenze | 90 Tage / 5 000 je Ordner | 30 Tage / 2 000 je Ordner | Speicher und Datenvolumen |
| App-Sperre | keine (Mac-Sperre genügt) | optional Face ID/Touch ID | Mobile Nutzung |
| Drive in Systemdateien | Drag & Drop mit Finder | Dateien-App über Export, später File Provider | Plattformmittel |

## 6. Definition of Done der iOS-App

1. Alle Pakete I0–I9 und I11 mit Belegen abgeschlossen.
2. Feature-Matrix: jede Zeile für iOS „umgesetzt“ oder begründet „Web-only“/„zurückgestellt“.
3. Kein Paymug-, Aktivierungs- oder Updater-Code.
4. E2E-Testplan grün auf iPhone- und iPad-Simulator; manueller Push- und Hintergrundtest auf einem echten iPhone.

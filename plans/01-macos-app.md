# M. Bauplan Tarle Mail für macOS

**Status:** Bauplan mit agententauglichen Arbeitspaketen. Kein Code in dieser Phase. Umsetzung erst nach Gate D (`plans/04-tests-und-release.md`).

**Umsetzungsstand 25.11.2026:** M1–M9 sind gebaut; M0.3 liegt als Routen-Referenz mit 102 Screenshots (hell und dunkel) vor (`docs/reference/web/README.md`); M10 ist optional und offen, M11 ist bis auf Signatur, Gerätetests und den macOS-UI-Testlauf erledigt. Siehe `docs/ROADMAP.md` und `docs/FEATURE_PARITY.md`. Dieser Plan bleibt die Anforderung.

**Bezug:** Gemeinsame Architektur und S-Pakete in `plans/03-gemeinsame-architektur.md`, Server-Erweiterungen (B-Pakete) in `plans/05-server-erweiterungen.md`.

## 1. Zielbild

Eine echte native macOS-27-App in SwiftUI für die private Nutzung auf eigenen Macs. Sie deckt den Mail-Funktionsumfang von Tarle Mail Web ab und bringt zusätzlich **Drive** und **Administration (Nutzerverwaltung, Postfächer, Domains, System)**. Die Bedienung folgt der Mailflare-Mac-App (Sidebar, Liste, Leser, Composer-Fenster, Titelleistensuche, Tastatur), Funktionen und Branding folgen Tarle Mail Web. Kalender und Booking sind zurückgestellt.

**Nicht enthalten:** Paymug-Lizenzprüfung, Aktivierung, Auto-Updater, Fremdanbieterkonten (Gmail, IMAP), KI-Assistent in der ersten Fertigstellung (siehe M10).

## 2. Informationsarchitektur

### Hauptfenster (`WindowGroup`, mehrere Fenster erlaubt)

`NavigationSplitView` mit drei Spalten:

| Spalte | Inhalt |
| --- | --- |
| Sidebar | **Favoriten**: Alle Eingänge, Markiert, Snoozed, Geplant, Entwürfe, Gesendet. **Je Konto bzw. Postfach** (eigene und geteilte, geteilte mit Rechte-Symbol): Eingang, Entwürfe, Gesendet, Archiv, Spam, Papierkorb, eigene Ordner (verschachtelt). **Bereiche**: Kontakte, Drive, Verwaltung (nur bei Admin-Scope). Unten: Sync-Status und Kontoauswahl |
| Inhaltsliste | Nachrichten- oder Konversationsliste des gewählten Ordners; in Drive die Dateiliste; in Verwaltung die Objektliste |
| Detail | Leser mit Konversation; in Drive Vorschau und Info; in Verwaltung der Objekteditor |

Bei schmalem Fenster klappt zuerst die Sidebar, dann die Liste ein. Die Toolbar trägt: Neue E-Mail, Antworten, Allen antworten, Weiterleiten, Archivieren, Löschen, Spam, Verschieben, Markieren, Snooze; rechts das Suchfeld (`.searchable` in der Titelleiste) und der Sync-Indikator.

### Weitere Szenen

| Szene | Zweck |
| --- | --- |
| Composer (`WindowGroup(for: DraftID.self)`) | Je Entwurf ein Fenster, wiederherstellbar nach Neustart |
| Einstellungen (`Settings`) | Tabs: Konten, Allgemein, Lesen, Verfassen, Signaturen, Abwesenheit, Regeln, Benachrichtigungen, Speicher, Tastatur, Erweitert |
| Nachricht im eigenen Fenster | Doppelklick auf eine Nachricht |
| Upload-Übersicht (Drive) | Hilfsfenster mit Warteschlange |
| `MenuBarExtra` | Nicht geplant (bewusst; Dock-Badge reicht) |

### Menüleiste (`Commands`)

Datei (Neue E-Mail ⌘N, Neues Fenster ⌥⌘N, Anhänge sichern), Bearbeiten (Suchen ⌥⌘F, Alle auswählen), Ansicht (Konversationen an/aus, Sidebar ⌃⌘S, Vorschau-Zeilen), Postfach (Alle abrufen ⇧⌘N wie in Apple Mail, Neuer Ordner), Nachricht (Antworten ⌘R, Allen antworten ⇧⌘R, Weiterleiten ⇧⌘F, Senden ⌘↩, Archivieren ⌃⌘A, Löschen ⌘⌫, Spam ⇧⌘J, Markieren ⇧⌘L, Gelesen/Ungelesen ⇧⌘U, Snooze, Original anzeigen ⌥⌘U), Format (Fett, Kursiv, Liste, Link), Fenster, Hilfe. Kürzel aus Mailflare werden übernommen; die Einzeltasten der Web-App (`c`, `e`, `#`, `r`, `!`, `j`/`k`, `g i` …) gibt es optional über Einstellungen › Tastatur. Befehlspalette mit ⌘K analog zur Web-App.

## 3. Etappen und Arbeitspakete

Format: **Abhängig von**, **Pfade**, **Umfang**, **Akzeptanz**, **Prüfung**. Pfade relativ zum Repo-Root; App-Code unter `apps/macOS/TarleMail/`, gemeinsamer Code unter `shared/TarleMailKit/`.

Standardprüfungen:
- `swift test --package-path shared/TarleMailKit`
- `xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-macOS -destination 'platform=macOS' -testPlan Unit`
- E2E: `scripts/contract-server.sh` starten, dann gleiches Schema mit `-testPlan E2E`

### M0. Vorbereitung

| Paket | Inhalt | Akzeptanz |
| --- | --- | --- |
| M0.1 | S0 erledigt (Team, Bundle-ID `<präfix>.mac`, App Group, Keychain Group) | Werte in `Config/Base.xcconfig` |
| M0.2 | `scripts/contract-server.sh`: startet `~/VSCode/mail-tarle` mit `npm run dev`, wartet auf Port 3000, ruft `npm run db:seed` (mit `?reset=1`) und danach `npm run db:seed:native` (B11), schreibt alle Testzugangsdaten in eine nicht eingecheckte `.contract.env` | Zweimal hintereinander ausführbar mit identischem Ergebnis; braucht B11 |
| M0.3 | Screenshot-Inventar der Web-App unter `docs/reference/web/<bereich>/`: Mail (`/inbox`, Konversation, `/starred`, `/snoozed`, `/scheduled`, `/drafts`, `/sent`, `/archived`, `/spam`, `/trash`, eigener Ordner, `/compose`, Suche, Befehlspalette), `/contacts`, Einstellungen (`/settings/account`, `inbox`, `security`, `app-passwords`, `rules`, `mailboxes`, `mailboxes/[id]`, `import`, `export`), `/drive` (alle Ansichten, Freigabe-Dialog, öffentlicher Link `/d/[token]`), Verwaltung (`/admin`, `general`, `branding`, `domains`, `mailboxes`, `mailboxes/[id]`, `accounts`, `accounts/[id]`, `accounts/[id]/password`, `accounts/[id]/permissions`, `routing`, `spam-filter`, `usage`, `ai-usage`, `activity`, `audit-logs`, `api-keys`, `backups`, `webhooks`) | Jede genannte Seite hat mindestens einen Screenshot in hell und dunkel |

### M1. Gerüst und App-Shell

- **M1.1 Projekt:** S1. **Akzeptanz:** leeres Hauptfenster startet.
- **M1.2 App-Shell**
  - **Abhängig von:** M1.1, S12a
  - **Pfade:** `apps/macOS/TarleMail/App/`, `…/Shell/`
  - **Umfang:** `@main`-App mit `WindowGroup`, `Settings`, `Commands`; Dependency-Container (Konten, Stores, Sync) als `@Observable` in der Environment; `NavigationSplitView` mit Platzhaltern; Zustandsansichten aus `TMDesign`; Wiederherstellung der Auswahl per `@SceneStorage`.
  - **Akzeptanz:** 1. Fenstergröße und Spaltenbreiten bleiben nach Neustart erhalten. 2. Alle Menüeinträge existieren und sind ohne Funktion deaktiviert. 3. VoiceOver liest die drei Bereiche korrekt.
- **M1.3 Design-Grundlage:** Asset-Katalog mit Markenakzent hell/dunkel, App-Icon aus `tarle-mail-mark.svg`, Typografie-Stile. **Akzeptanz:** Kontrast ≥ 4,5:1 für Text auf Akzent in beiden Modi.

### M2. Anmeldung und Konten

- **Abhängig von:** S4, B1 (für erweiterte Scopes)
- **M2.1 Onboarding-Fenster**
  - **Umfang:** Schritt 1 Serveradresse (Vorschlag aus E-Mail-Domain, HTTPS erzwungen, Prüfung über `/.well-known/jmap`). Schritt 2 E-Mail, Passwort, Gerätename (Standard: Mac-Name). Schritt 3 bei `mfaRequired` Code-Eingabe (6-stellig TOTP oder Recovery-Code) mit `textContentType(.oneTimeCode)`. Bei 403 „nur Passkey“: erklärender Zustand mit Link „App-Passwort in Tarle Mail erstellen“ (öffnet `/settings/app-passwords` im Browser) und Feld für das App-Passwort. Fehlerzustände: falsche Daten, deaktiviert, Rate-Limit mit Countdown, Server nicht erreichbar, kein Tarle-Mail-Server.
  - **Akzeptanz:** 1. Jeder Zweig aus S4 hat eine sichtbare UI und einen UI-Test. 2. Passwort wird nach dem Login verworfen, nur der Schlüssel liegt im Keychain.
- **M2.2 Kontoverwaltung**
  - **Umfang:** Mehrere Konten (auch verschiedene Server); Konto-Tab in den Einstellungen mit Name, Server, Schlüsselart, Scopes, Gerät abmelden; Abmelden nach S4 (Geräteschlüssel: `DELETE /api/auth/device`; App-Passwort: Hinweis, es in der Web-App zu widerrufen), dazu Push abmelden, Keychain-Eintrag und Datenbank löschen; bei App-Passwort-Konten sind Kontakte, Drive, Verwaltung und Tarle-Extras ausgeblendet mit Erklärung „Mit App-Passwort nur Mail verfügbar“; Hinweis, wenn der Server den Schlüssel widerrufen hat (401) mit „Erneut anmelden“.
  - **Akzeptanz:** 1. Nach Abmelden existiert keine Datei und kein Keychain-Eintrag des Kontos. 2. Widerruf im Web führt in der App innerhalb eines Sync-Zyklus zum Zustand „Erneut anmelden“.
- **M2.3 Postfächer und Rechte**
  - **Umfang:** `GET /api/v1/me` und JMAP `Mailbox/get` ergeben die Sidebar; geteilte Postfächer zeigen ihr Recht als Symbol mit Tooltip (Nur lesen, Senden im Auftrag, Senden als, Vollzugriff); Identitäten aus `Identity/get`.
  - **Akzeptanz:** Seed mit je einem geteilten Postfach pro Rechtestufe zeigt vier unterschiedliche, korrekt beschriftete Einträge.

### M3. Mail lesen

- **Abhängig von:** S5, S6, S7, S9, M2, S11.extras (B3), S11.settings (B4); „In Drive speichern“ erst ab S11.drive (B6)
- **Pfade:** `apps/macOS/TarleMail/Mail/Sidebar/`, `…/Mail/List/`, `…/Reader/`
- **M3.1 Sidebar mit Zählern:** Ungelesen-Zähler aus `Mailbox/get` (`unreadEmails`), Snoozed/Geplant aus B3 `counts`; Ordner ein-/ausklappbar; Kontextmenü (Alle als gelesen, Neuer Unterordner, Umbenennen, Löschen bei Recht).
- **M3.2 Nachrichtenliste**
  - **Umfang:** `List` mit Mehrfachauswahl; Zeile: Absender (bzw. Empfänger in Gesendet), Betreff, Vorschau (0–3 Zeilen einstellbar), Datum relativ, Anhang-, Markierungs- und Ungelesen-Indikator, Konversationsanzahl, BIMI-Logo oder Avatar; Konversationsmodus über `Thread/get`; Nachladen beim Scrollen (Seiten zu 100); „Neue Nachrichten“-Hinweis ohne Springen der Auswahl; Swipe per Trackpad (Archiv, Löschen) als Option.
  - **Akzeptanz:** 1. 10 000 Mails im Cache scrollen ohne Ruckeln (Instruments: keine Frames > 16 ms im Release-Build). 2. Auswahl bleibt bei eintreffender Mail stehen.
- **M3.3 Leser**
  - **Pfade:** `…/Reader/`, `…/Reader/MailWebView.swift` (NSViewRepresentable)
  - **Umfang:** Konversation mit aufklappbaren Nachrichten (neueste offen); Header mit Absender, Empfänger, Datum, Identität; HTML über `TMMailContent` und `WKWebView` (JavaScript aus, `WKContentRuleList` blockt alles Externe, eigene Höhenberechnung ohne Scroll im Scroll); Banner „Externe Inhalte blockiert“ mit „Einmal laden“ und „Immer für Absender“ (B4 Remote-Inhalte, Laden ausschließlich über den Bild-Proxy); Navigationsregel aus S9 über `WKNavigationDelegate` (jede Navigation abbrechen, Ziel anzeigen, extern öffnen, `mailto:` in den Composer); Links zeigen beim Hover das echte Ziel; Anhänge als Karten mit Quick Look (`QLPreviewPanel`), Sichern, Öffnen, „In Drive speichern“ (B3); Original anzeigen (Blob `msg~…`); Vorladen der nächsten Nachricht.
  - **Akzeptanz:** 1. Testkorpus aus S9 rendert ohne Netzwerkzugriff (geprüft über Rule-List-Log). 2. Lesen markiert nach 1 s als gelesen (einstellbar: sofort, nach Zeit, nie). 3. Ein Klick auf einen Link lädt nichts im WebView (UI-Test), `javascript:`-Links bewirken nichts.
- **M3.4 Schnellantwort** unter der Konversation wie bei Mailflare (einzeiliges Feld, das zum Composer erweitert). **Akzeptanz:** Senden aus der Schnellantwort nutzt denselben Outbox-Weg wie der Composer.

### M4. Organisieren, Suche, Tastatur

- **Abhängig von:** M3, S11.settings (B4) für Ordnerfarben und Reihenfolge
- **Pfade:** `apps/macOS/TarleMail/Mail/Actions/`, `…/Search/`, `…/Commands/`
- **M4.1 Aktionen:** Archivieren, Löschen (aus Papierkorb endgültig mit Bestätigung), Spam/Kein Spam, Verschieben (Menü, Drag & Drop auf Sidebar-Ordner), Markieren, Gelesen/Ungelesen; Einzel- und Mehrfachauswahl; Rückgängig (⌘Z) über die Outbox, solange nicht übertragen. Aktionen ohne Recht (z. B. `read_only`) sind deaktiviert mit Erklärung.
  - **Akzeptanz:** Jede Aktion optimistisch, Rollback bei Serverfehler mit Hinweis; UI-Test pro Aktion.
- **M4.2 Ordnerverwaltung:** Anlegen, Umbenennen, Verschachteln, Löschen über `Mailbox/set`; Farben und Reihenfolge über B4.
- **M4.3 Suche**
  - **Umfang:** Suchfeld in der Titelleiste; Syntax der Web-App (`from:`, `to:`, `subject:`, `has:attachment`, `is:unread|read|starred`, `after:`, `before:`, `newer:`, `older:`, Anführungszeichen, `-ausschluss`) wird in einen JMAP-`FilterOperator` übersetzt; sofortige Treffer aus dem lokalen FTS-Index, danach Servertreffer (`Email/query` mit `text`) und `SearchSnippet/get` für Hervorhebungen; Suchtokens als Chips; Bereich: aktueller Ordner oder alle Postfächer; letzte Suchen.
  - **Akzeptanz:** Parser-Tests für jedes Schlüsselwort aus `src/lib/search/query-utils.ts`; lokale Treffer < 100 ms bei 50 000 Mails.
- **M4.4 Tastatur und Befehlspalette:** Menükürzel aus Abschnitt 2; optionale Web-Einzeltasten; Befehlspalette ⌘K mit den Kategorien der Web-App (Aktionen, Navigation, Einstellungen, Verwaltung, Postfächer, Suche). **Akzeptanz:** Jede Hauptaktion ist ohne Maus erreichbar (UI-Test, der nur Tastatur nutzt).

### M5. Verfassen und Versand

- **Abhängig von:** S8, M3, S11.extras (B3: Vorlagen, geplanter Versand), S11.settings (B4: Signaturen, Anhang-Richtlinie), S11.contacts (B5: Vervollständigung); Drive-Link für große Anhänge erst ab S11.drive (B6)
- **Pfade:** `apps/macOS/TarleMail/Compose/`
- **M5.1 Composer-Fenster**
  - **Umfang:** Absender-Auswahl aus Identitäten mit Recht `send_as`/`send_on_behalf` (bei „im Auftrag“ sichtbarer Hinweis); An/Cc/Bcc als Token-Feld mit Vervollständigung (lokal bekannte Adressen + B5); Betreff; Rich-Text-Editor (`TextEditor` mit `AttributedString`, Formatierungsleiste: Fett, Kursiv, Unterstrichen, Durchgestrichen, Listen, Zitat, Link) mit HTML- und Plaintext-Erzeugung; Signatur je Identität (B4) automatisch; Antworten, Allen antworten, Weiterleiten mit Zitat, `In-Reply-To` und `References`.
  - **Akzeptanz:** 1. Antwort landet beim Empfänger im selben Thread (E2E gegen lokale Instanz). 2. Absender ohne Senderecht ist nicht wählbar.
- **M5.2 Anhänge:** Drag & Drop, Einfügen aus der Zwischenablage, Dateidialog, Bildvorschau; Upload als JMAP-Blob bis 10 MB; größere Dateien: Angebot „Als Drive-Link senden“ (B6) gemäß Anhang-Richtlinie (`maxMb`, `cloudThresholdBytes` aus `GET /api/v1/me`); Fortschritt und Abbruch.
- **M5.3 Entwürfe:** Autosave alle 5 s und beim Schließen (`Email/set` im Drafts-Ordner, Ersetzen über Destroy+Create mit gleicher `Message-ID`); Wiederherstellung nach Absturz; Konflikt, wenn derselbe Entwurf auf einem anderen Gerät geändert wurde: Hinweis mit Wahl „Diese Version behalten“ oder „Andere laden“.
- **M5.4 Versand:** Rückgängig-Banner während der Verzögerung (S8); Status in der Outbox; Fehler mit Wiederholen, das zuerst die Idempotenzprüfung durchläuft; Vorlagen-Menü (B3); geplanter Versand über Datumsauswahl (B3 `scheduledAt`).
  - **Akzeptanz:** 1. Netz während des Sendens trennen → kein Doppelversand (E2E mit Proxy, der die Antwort verwirft). 2. Geplante Mail erscheint unter „Geplant“ und lässt sich umplanen und abbrechen.

### M6. Tarle-spezifische Mailfunktionen und Einstellungen

- **Abhängig von:** S11.extras, S11.settings, S11.contacts (B3, B4, B5), M4, M5
- **Pfade:** `apps/macOS/TarleMail/Mail/Extras/` (M6.1–M6.5), `…/Contacts/` (M6.6), `…/Settings/` (M6.7)

| Paket | Funktion | macOS-Einstieg |
| --- | --- | --- |
| M6.1 | Snooze mit Vorschlägen (Später heute, Morgen, Wochenende, Nächste Woche, Datum) | Toolbar-Menü, Kontextmenü, Ordner „Snoozed“ |
| M6.2 | Follow-ups: Erinnern, wenn keine Antwort bis … | Composer-Menü und Nachrichtenmenü; Liste fälliger Follow-ups in „Alle Eingänge“ oben |
| M6.3 | Vorlagen verwalten | Einstellungen › Verfassen, Composer-Menü |
| M6.4 | Konversationsnotizen | Inspektor-Seitenleiste im Leser (⌥⌘I) |
| M6.5 | Newsletter abmelden, Absenderprüfung (SPF/DKIM/DMARC), Spam-Score, Öffnungen gesendeter Mails (falls B3 sie anbietet) | Leser-Header: Abmelden-Button, Info-Popover am Absender, in Gesendet ein Öffnungs-Indikator |
| M6.6 | Kontakte: Liste, Detail, Bearbeiten, Sperren | Sidebar-Bereich „Kontakte“ |
| M6.7 | Einstellungen-Tabs: Allgemein (Zeitzone, Lesen-Markierung, Vorschauzeilen), Lesen (Remote-Inhalte, Konversationen), Verfassen (Rückgängig-Zeit, Standardformat, Vorlagen), Signaturen je Postfach, Abwesenheit je Postfach, Regeln (Postfach-Routing-Regeln), Weiterleitung, Spam, Papierkorb-Aufbewahrung, Geräte, Sicherheit (Link ins Web für Passwort, Passkeys, TOTP, App-Passwörter) | `Settings`-Szene |

**Akzeptanz je Paket:** Funktion verhält sich wie in der Web-App (Vergleich mit Screenshot-Inventar M0.3), Zustände Laden, Leer, Fehler, Offline, Keine Berechtigung vorhanden, UI-Test für den Hauptweg.

### M7. Offline, Benachrichtigungen, Leistung

- **M7.1 Offline:** Sync-Zustandsautomat aus S7 sichtbar (Sidebar-Fuß: „Aktualisiert vor 2 Min.“, „Offline – 3 Aktionen ausstehend“); Outbox-Ansicht mit Wiederholen und Verwerfen; Speicher-Tab mit Grenzen je Ordner und „Lokale Daten löschen“. **Akzeptanz:** Offline-Testkatalog aus `plans/04` (Q6) vollständig grün.
- **M7.2 Live-Updates:** EventSource je Konto im Vordergrund und Hintergrund (macOS-App läuft weiter), Reconnect mit Backoff, Pausieren bei Schlaf und Netzverlust (`NWPathMonitor`).
- **M7.3 Benachrichtigungen:** Primär APNs über S10 mit Notification Service Extension (`apps/macOS/NotificationService/`) und entschlüsselter Vorschau; ohne Developer-Mitgliedschaft Fallback: lokale `UNNotification` aus dem Sync. Aktionen in der Mitteilung: Archivieren, Als gelesen, Antworten. Dock-Badge = Ungelesen in Eingängen (einstellbar). Keine doppelte Mitteilung, wenn Push und Sync dieselbe Mail melden (Deduplizierung über `messageId`).
- **M7.4 Leistungsbudgets:** Kaltstart bis zur Liste < 1 s mit Cache; Wechsel zwischen Nachrichten < 100 ms bei vorgeladener Nachricht; Speicher < 400 MB bei 50 000 gecachten Mails. **Prüfung:** Instruments-Messung dokumentiert in `docs/perf/macos.md`.

### M8. Drive

- **Abhängig von:** S11.drive (B6), S12b
- **Pfade:** `apps/macOS/TarleMail/Drive/`
- **M8.1 Browser:** Sidebar-Bereich „Drive“ mit Unterpunkten Meine Dateien, Für mich freigegeben, E-Mail-Anhänge, Papierkorb; Inhaltsspalte als `Table` (Name, Geändert, Größe, Eigentümer, Freigabe) mit Sortierung, Pfadleiste, Suche und Typfilter; Speicherbalken (belegt/Kontingent).
- **M8.2 Dateiaktionen:** Ordner anlegen, Umbenennen, Verschieben (Drag & Drop, Menü), Papierkorb, Wiederherstellen, endgültig löschen (nur Eigentümer, mit Bestätigung); Mehrfachauswahl.
- **M8.3 Upload und Download:** Drag & Drop aus dem Finder, Dateidialog, Ordner-Upload; Warteschlange mit 64-MiB-Teilen, Fortsetzen nach Neustart über Fingerprint, Pausieren, Abbrechen; Download mit Fortschritt; Drag aus der App in den Finder (`NSItemProvider` mit Promise-Datei).
- **M8.4 Vorschau und Teilen:** Quick Look; Freigabe an Nutzer (Ansehen/Bearbeiten) mit Adressvervollständigung; öffentlicher Link an/aus mit Kopieren und Teilen-Menü; deutlicher Hinweis, dass Links ohne Ablaufdatum gelten.
- **Akzeptanz:** 1. Upload 1 GiB übersteht Netzabbruch und App-Neustart. 2. Quota-Überschreitung zeigt den Server-Fehler verständlich. 3. Rechte (Eigentümer/Bearbeiten/Ansehen) steuern die verfügbaren Aktionen korrekt.

### M9. Administration

- **Abhängig von:** S11.admin.* (B2, B7, B8, B9), S12c
- **Pfade:** `apps/macOS/TarleMail/Admin/`
- **Sichtbarkeit:** Sidebar-Bereich „Verwaltung“ nur bei Rolle `admin` laut `GET /api/v1/me` und Geräteschlüssel (nicht bei App-Passwort). **Entsperren:** Beim Öffnen fragt ein Sheet Passwort und TOTP-Code ab und holt das Admin-Token (B2, 12 h); Ablauf wird angezeigt, „Verwaltung sperren“ verwirft es sofort. Ohne TOTP am Konto: Hinweis und Link zur Web-Verwaltung. Unterpunkte nach den Scopes im Token (Nutzer, Postfächer, Domains, Routing, System).
- **M9.1 Nutzer:** `Table` aller Konten (Name, E-Mail, Rolle, Status, Speicher, letzte Aktivität), Suche, Filter (aktiv, deaktiviert, gelöscht); Anlegen-Sheet (Benutzername, Domain, Passwort-Generator, Rolle, Aliase); Detail im Inspektor: Name, Rolle, Deaktivieren, Drive an/aus, Verwaltungsrechte, Weiterleitung, Postfächer, Freigaben; Passwort zurücksetzen und Wiederherstellungslink mit Step-up-Sheet (B2); Löschen mit Übertragungsziel und Wiederherstellen.
- **M9.2 Postfächer und Freigaben:** Liste mit Typ (persönlich/geteilt), Eigentümer, Speicher, Sendelimit; Anlegen, Bearbeiten, Löschen; Freigaben eines geteilten Postfachs als Liste Nutzer × Rechtestufe mit Picker; Aliase hinzufügen/entfernen; Eigentum umstellen.
- **M9.3 Domains und Routing:** Domainliste mit DNS-Status-Ampel; Detail mit DNS-Einträgen (kopierbar), Health-Prüfung und Reparatur, Versand-/Empfangsprovider-Zuordnung, Fallback-Reihenfolge, Tracking-Host, BIMI-Logo; Domain-Routing-Regeln inklusive Catch-all als sortierbare Liste mit Editor (Feld, Operator, Wert, Aktion, Ziel, Priorität).
- **M9.4 System (nur Primär-Admin):** Allgemeine Limits, Provider-Status und -Limits, Usage und AI-Usage als Diagramme (Swift Charts), Audit-Log und Aktivität als filterbare Tabellen, Webhooks (anlegen, testen, Zustellungen, erneut senden, Secret rotieren), Backups (auflisten, anlegen, löschen).
- **Web-only, als Link:** Provider-Zugangsdaten, Branding ändern, Backup-Wiederherstellung und -Download, Primär-Admin übertragen, Admin-API-Schlüssel.
- **Akzeptanz:** 1. Ein Nicht-Admin sieht den Bereich nicht und erhält bei direktem Aufruf einen „Keine Berechtigung“-Zustand. 2. Jede destruktive Aktion (Konto löschen, Domain entfernen, Postfach löschen) verlangt eine Bestätigung mit dem Objektnamen. 3. UI-Test: Konto anlegen, Postfach teilen, Recht ändern, Konto deaktivieren.

### M10. Assistent (optional, nicht Teil der ersten Fertigstellung)

Die Web-Agent-Routen (`/api/agent/*`) sind Session-only. Vor einer Umsetzung braucht es ein eigenes B-Paket (Chat-Streaming, Bestätigungen, Freigaben unter `/api/v1/agent`) oder die Nutzung des vorhandenen MCP-Endpunkts mit einem MCP-Schlüssel. Regel in jedem Fall: Die KI sendet nie selbst; Entwürfe öffnen im Composer.

### M11. Qualität und private Auslieferung

- **Pfade:** `docs/qa/macos/` (Prüfprotokolle), Korrekturen in den jeweiligen App-Ordnern
- **M11.1 Barrierefreiheit:** VoiceOver-Rundgang aller Szenen, Tastaturnavigation, Kontrast hoch, Reduced Motion, Text bis „Extra groß“ in den Einstellungen.
- **M11.2 Lokalisierung:** Deutsch und Englisch vollständig im String Catalog, keine abgeschnittenen deutschen Texte.
- **M11.3 Sicherheit:** Prüfung gegen `docs/SECURITY.md` und `plans/04` Q4; `security-review` über den Gesamtdiff.
- **M11.4 Auslieferung:** Archiv mit Developer-ID-Signatur und Notarisierung (bei bezahlter Mitgliedschaft) oder Apple-Development-Signatur für eigene Macs; Hardened Runtime, App Sandbox mit Netzwerk-Client und benutzergewählten Dateien; Update = neuer Build aus diesem Repo, kein In-App-Updater.
- **Akzeptanz:** Release-Checkliste macOS in `plans/04` (Q7) vollständig mit Belegen.

## 4. Reihenfolge und Parallelität

```text
M0 (B11) → M1 (S12a) → M2 (B1) → M3 (B3, B4) → M4 ─┬─ M5 → M6 → M7 → M11
                                                    ├─ M8   (B6, S12b)
                                                    └─ M9   (B2, B7–B9, S12c)
```

M8 und M9 berühren getrennte Ordner (`…/Drive/`, `…/Admin/`) und können parallel zu M5–M7 laufen. Die iOS-App startet nach M3 (gemeinsame Pakete stabil).

## 5. Definition of Done der macOS-App

1. Alle Pakete M0–M9 und M11 mit Belegen abgeschlossen.
2. Feature-Matrix `docs/FEATURE_PARITY.md`: jede Zeile für macOS „umgesetzt“ oder begründet „Web-only“/„zurückgestellt“.
3. Kein Paymug-, Aktivierungs- oder Updater-Code (Suche im Repo leer).
4. E2E-Testplan grün gegen die lokale Instanz; Smoke-Test gegen die eigene Produktivinstanz manuell mit eigenem Konto.

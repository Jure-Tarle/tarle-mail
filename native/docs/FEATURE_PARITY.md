# Feature-Matrix: Tarle Mail Web zu macOS und iOS

**Quelle:** Tarle Mail Web Commit `23a2df6100047846dd4869b7db96c5ae6100d324`, README, NOTICE, docs/api.md und relevante Routen. Die Matrix war ein Planungsinventar; seit 22.11.2026 trägt sie den Umsetzungsstand.

**Stand 24.11.2026**, Branch `agent/2026-11-22-native-apps`. Jede Zeile ist gegen den Code geprüft (`apps/macOS`, `apps/iOS`, `shared/TarleMailKit`), nicht gegen Aufgabenvermerke. „Umgesetzt“ heißt: im Code vorhanden und von Tests im Simulator oder in den gehosteten Mac-Tests abgedeckt. Es heißt nicht: auf einem echten Gerät mit dem Produktivserver abgenommen.

Legende Priorität: P1 Kern für erste native Mail-Nutzung, P2 ausgebaute Mail, P3 Tarle-Mail-Suite, P4 Administration oder optional.

Legende Status:

- **umgesetzt**: Funktion vorhanden.
- **teilweise**: Kern vorhanden, der genannte Teil fehlt.
- **in Arbeit**: wird gebaut, noch nicht zusammengeführt (zurzeit keine Zeile).
- **Web-only**: bewusst nur in der Web-App, die Apps verlinken dorthin.
- **blockiert**: braucht etwas, das nur der Projektinhaber liefern kann (Developer-Team, App Group, APNs-Schlüssel, Signierung).
- **zurückgestellt** und **verboten**: Entscheid vom 22.11.2026 beziehungsweise NOTICE.

## Web-Funktionen

| Web-Funktion | macOS | iOS | Prio / Quelle |
| --- | --- | --- | --- |
| Kontoanmeldung, App-Passwörter, MFA | **umgesetzt** (M2): Gerätelogin mit Passwort, TOTP- oder Recovery-Code, App-Passwort-Anmeldung; App-Passwörter und Schlüssel anlegen bleibt Web-only (Link). | **umgesetzt** (I2): wie macOS, dazu Passwort-AutoFill und optionale Face-ID-Sperre. | P1 / auth/device, JMAP |
| Mehrere Domains und Accounts | **umgesetzt**: Konten in Einstellungen › Konten, Kontowechsel im Menü der Sidebar. | **umgesetzt**: Konten im Einstellungen-Sheet, aktives Konto wählbar. | P1 / JMAP |
| Persönliche, gemeinsame Postfächer, Rechte | **umgesetzt**: Sidebar mit Rechte-Anzeige; Aktionen nach Berechtigung gesperrt. | **umgesetzt**: Postfachgruppen mit Rechte-Symbol; Aktionen nach Berechtigung gesperrt. | P1 / Mailbox/get |
| Inbox, Sent, Drafts, Trash, Spam, Archive, Markiert, Zurückgestellt, Geplant, eigene Ordner | **umgesetzt** (M3, M4). | **umgesetzt** (I3, I4). | P1 / Email, Mailbox |
| Markierungen, Verschieben, Mehrfachauswahl, Ordner verwalten | **umgesetzt** (M4): ⌘/⇧-Klick, Drag & Drop von Nachrichten, Befehlspalette ⌘K. | **umgesetzt** (I4): Bearbeiten-Modus, Wischaktionen, Kontextmenü, Ordnerverwaltung. | P1 / JMAP |
| Threads und Konversationsansicht | **umgesetzt** (R2): Menü Darstellung › „Konversationen anzeigen“ gruppiert die Liste auf eine Zeile je Thread mit Nachrichtenzahl (`MessageListModel.groupsConversations`); der Leser zeigt den ganzen Thread, älteste zuerst, geöffnete und neueste Nachricht aufgeklappt, „Alle aufklappen/zuklappen“ (`ConversationReaderModel`); Nachricht im eigenen Fenster. Tests `ConversationReaderTests`; die UI-Tests `ConversationUITests` laufen erst mit dem Developer-Modus. | **umgesetzt** (I0.1, 25.11.2026): Die Konversationsansicht zeigt alle Nachrichten des Threads der geöffneten Nachricht (`ConversationModel`). Der Konversationsmodus der Liste („Show Conversations“ im Mehr-Menü der Liste und unter Einstellungen › Lesen, je Gerät gespeichert, standardmäßig aus) zeigt eine Zeile je Thread mit Anzahl; ein Tipp öffnet die Konversation. Zurückgestellt und Geplant bleiben ungruppiert. | P1/P2 / JMAP und Web |
| Suche, Filter, Regeln (Labels gibt es im Web nicht, nur Ordner) | **umgesetzt** (M4, M6): Suchfeld mit Filter-Chips, Bereich dieser Ordner oder alle; Regeln je Postfach. | **umgesetzt** (I4, I6): Such-Tab mit Tokens und Bereich; Regeln je Postfach. | P2 / JMAP + REST |
| Versand, Antwort, Weiterleitung, Cc/Bcc, Senden mit Rückgängig | **umgesetzt** (M5): Composer-Fenster, Outbox, kein Doppelversand bei unklarer Antwort. | **umgesetzt** (I5): Composer-Sheet (iPhone) oder Fenster (iPad), Share Extension. | P1 / EmailSubmission |
| Entwürfe: Autosave und Konflikte | **umgesetzt** (M5, R1): Autosave und Wiederaufnahme; bei einer Änderung auf einem anderen Gerät fragt der Composer „Diese Version behalten“ oder „Andere Version laden“ (`resolveConflict`, `ComposerConflictTests`). | **umgesetzt** (I5): Autosave im `ComposeVault` (überlebt Beenden, Test `testDraftSurvivesTermination`); bei einer Änderung auf einem anderen Gerät fragt der Composer „Behalten“ oder „Andere Version laden“ (`ComposerConflictTests`). | P1 / JMAP |
| Anhänge und HTML | **umgesetzt** (M3, M5, R1, R2): Drag & Drop, Quick Look, geschützter WKWebView mit gesperrten Remote-Bildern; „Original anzeigen“ (⌥⌘U, `OriginalMessageSheet`); große Anhänge als Drive-Link statt Anhang (`ComposerDriveLinkTests`). | **umgesetzt** (I3, I5): Dateien, Fotos, Kamera, Dokumentenscanner, Quick Look, geschützter WKWebView, „Original anzeigen“ (UI-Test), Drive-Link statt eines großen Anhangs (`ComposerDriveLinkTests`). | P1/P2 / JMAP blobs |
| Signaturen, Templates, Quick Replies | **umgesetzt** (M3.4, M6): Signatur je Postfach, Vorlagen im Composer, Schnellantwort-Feld im Leser. | **umgesetzt** (I6): Signatur je Postfach, Vorlagen im Composer. Ein Schnellantwort-Feld gibt es nicht; geantwortet wird im Sheet. | P2 / Web-API |
| Snooze, Scheduled Send, Undo Send | **umgesetzt** (M5, M6): braucht den Scope `mail:extras`. | **umgesetzt** (I5, I6): braucht den Scope `mail:extras`. | P2 / Web-API |
| Auto-Reply, Forwarding, Follow-ups | **umgesetzt** (M6): Einstellungen und fällige Follow-ups; braucht `settings` beziehungsweise `mail:extras`. | **umgesetzt** (I6): wie macOS. | P2 / Web-API |
| BIMI und Bildschutz | **umgesetzt**: Absenderprüfung mit BIMI-Logo, Remote-Bilder gesperrt und über den Server-Proxy geladen. | **umgesetzt**: wie macOS. | P2 / serverseitig |
| Kontakte, Aliases, Catch-all | **umgesetzt** (M6, M9): Kontakte mit Scope `contacts`; Aliase und Catch-all in der Verwaltung (nur Admin). | **umgesetzt** (I6, I9): wie macOS. | P2 / Web-API |
| Kalender, Zeitzonen, Einladungen | **zurückgestellt** (Entscheid 22.11.2026) | **zurückgestellt** (Entscheid 22.11.2026) | api/calendar |
| Öffentliche Booking-Seiten und Hosts | **zurückgestellt** (Entscheid 22.11.2026) | **zurückgestellt** (Entscheid 22.11.2026) | api/booking |
| Drive, Ordner, Upload, Sharing | **umgesetzt** (M8): Browser, Dateiaktionen, Upload und Download, Vorschau, Teilen; „Anhang in Drive speichern“ im Anhang-Menü und im Menü Ablage (ohne Ordnerwahl, Ziel legt der Server fest). | **umgesetzt** (I8, I3.3): Orte, Ordner, Liste und Raster, Aktionen, Hintergrund-Uploads, „In Drive sichern“ aus der Share Extension, Deep Link `drive/item/<id>`, Vorschau, Freigaben; „Anhang in Drive speichern“ im Anhang-Menü und im Kontextmenü des Anhangs im Leser (Toast mit „In Drive zeigen“; 413, offline, 404 benannt; Tests `AttachmentDriveSaveTests` und vier UI-Tests). Hintergrund-Uploads belegt nur ein Gerät (`docs/qa/ios/device-matrix.md`). | P3, Pflicht / B6 `/api/v1/drive` |
| KI-Assistent: Chat, Prüfen und Senden, Diktat, automatische Antwortentwürfe, Umschreiben | **umgesetzt** (M10, 03.12.2026, `plans/06`): Assistent als Inspector-Spalte (⇧⌘A), Prüfen und Senden nur über die Freigabe des Servers, Diktat, Einstellungen je Postfach mit Auftragsliste, „Mit KI umschreiben“ im Composer. Scope `agent`, ältere Anmeldungen müssen sich neu anmelden. Oberfläche nicht im laufenden Mac geprüft, nur gebaut und mit Package-Tests. | **umgesetzt** (I10, 03.12.2026): Assistent als Sheet aus Liste und Leser, sonst wie macOS; im Simulator geprüft (Chat, Prüfen und Senden, Umschreiben, Einstellungen). MCP bleibt Web-only. | P3, optional / B18 `/api/v1/agent` |
| Nutzerverwaltung, Postfächer, Freigaben, Aliase | **umgesetzt** (M9.1, M9.2): Entsperren mit Passwort und Code. Passwort, Passkey und Primär-Admin übertragen sind Web-only. | **umgesetzt** (I9): wie macOS. | P3, Pflicht / B7 |
| Cloudflare-Domains, DNS, Routing | **umgesetzt** (M9.3): Domains, DNS, Gesundheit, Routing-Regeln. Zugangsdaten der Provider sind Web-only. | **umgesetzt** (I9): wie macOS. | P4 / B8 |
| Versandprovider, Limits, Fallbacks | **umgesetzt**: Provider-Status, Limits und Auswahl in Verwaltung › System und Domains. Zugangsdaten (Resend, AWS, SMTP) sind Web-only. | **umgesetzt**: wie macOS. | P4 / docs/providers.md |
| Audit, Backups, Usage, Webhooks | **umgesetzt** (M9.4): Audit-Log, Aktivität, Nutzung, KI-Nutzung, Webhooks, Backups (Liste, Erstellen, Löschen). Backup-Wiederherstellung und -Download sind Web-only. | **umgesetzt** (I9): wie macOS. | P4 / B9 |
| Passkeys und zwei Faktoren | **teilweise**: Anmeldung mit TOTP und Recovery-Code umgesetzt. Passkey-only-Konten melden sich mit einem App-Passwort an (der Gerätelogin des Servers lehnt sie ab). Passkeys und TOTP einrichten ist Web-only. | **teilweise**: wie macOS. | P1/P2 / auth |
| Mehrsprachigkeit, Branding, Dark Mode | **umgesetzt**: Deutsch und Englisch mit geprüftem Katalog (`scripts/check-localization.sh`), Dark Mode, Markenakzent. Branding ändern ist Web-only. | **umgesetzt**: wie macOS; Barrierefreiheit siehe `docs/qa/ios/accessibility.md`. | P2 |
| Paymug-Aktivierung | **verboten**: kein Code; Suche nach `paymug` in `apps`, `shared`, `scripts` ohne Treffer (24.11.2026). | **verboten**: wie macOS. | NOTICE |
| Destruktives Upstream-Auto-Update | **verboten**: kein Updater-Code. | **verboten**: wie macOS. | NOTICE |

## Native Funktionen ohne Web-Zeile

| Funktion | macOS | iOS | Quelle |
| --- | --- | --- | --- |
| Offline-Cache, Outbox, Sync-Status, Speichergrenzen | **umgesetzt** (M7.1) | **umgesetzt** (I7.1) | plans/01 M7, plans/02 I7 |
| Live-Updates (EventSource) | **umgesetzt**: dauerhaft, pausiert bei Schlaf und Netzverlust. | **umgesetzt**: nur im Vordergrund. | M7.2, I7.2 |
| Lokale Mitteilungen mit Aktionen | **umgesetzt**: Antworten, Archivieren, Als gelesen; Dock-Badge. | **umgesetzt**: gleiche Aktionen, nur mit entsperrtem Gerät; Badge. | M7.3, I7.3 |
| Push (APNs) mit Notification Service Extension | **blockiert**: Extension nicht gebaut; braucht Developer-Team, `aps-environment`, APNs-Schlüssel und den Push-Betrieb im Web-Repo (B10). | **blockiert**: Registrierung, Extension und Entschlüsselung sind gebaut, aber ausgeschaltet (`TMPushRegistration` = `NO`). Braucht Team, App Group, Keychain-Gruppe und APNs-Schlüssel. | M7.3, I7.3, B10 |
| Hintergrundaktualisierung | nicht nötig (App läuft weiter) | **umgesetzt**: `BGAppRefreshTask`, nicht auf einem Gerät geprüft. | I7.4 |
| Share Extension | nicht vorgesehen | **blockiert**: Code und Übergabeformat fertig; die App Group `group.com.tarle.mail` braucht das Team, sonst zeigt die Extension „nicht eingerichtet“. | I5 |
| Befehlspalette und Tastaturkürzel | **umgesetzt**: ⌘K, Web-Einzeltasten optional. | **umgesetzt**: Kürzel am iPad mit Hardware-Tastatur (`MailCommands`, Menü- und ⌘-Halten-Übersicht); ⌘N und ⌘R sind in UI-Tests belegt, die Übersicht muss noch an einem Gerät mit Tastatur geprüft werden. | M4, I11.1 |
| Deep Links (`tarlemail://`), `mailto:` | nicht vorgesehen | **umgesetzt**: `account/<id>/mailbox/<id>[/email/<id>]`, `compose`, `drive` und `drive/item/<id>` sowie `mailto:` (`AppLink.parse`, `AppLinkTests`, UI-Tests für Kaltstart). Ob iOS die App für `mailto:` als Standard zulässt, ist offen und nur an einem Gerät zu klären. | plans/02 Abschnitt 2 |
| App-Sperre (Face ID, Touch ID) | nicht vorgesehen | **umgesetzt** | I2 |
| Handoff, App Intents, Widget, File Provider | **zurückgestellt** (optional) | **zurückgestellt** (optional, I10, nicht begonnen) | I10 |
| Import und Export von Nachrichten | **Web-only** (nicht im Plan) | **Web-only** (nicht im Plan) | Web `/settings/import`, `/settings/export` |
| Admin Spam-Filter, API-Schlüssel, Branding | **Web-only** (nicht im Plan, Schlüssel und Branding bewusst) | **Web-only** | Web `/spam-filter`, `/api-keys`, `/branding` |
| Signierung, Installation auf eigenen Geräten, Archiv auf einem zweiten Mac | **blockiert**: braucht Team und Signierung des Projektinhabers; der macOS-UI-Testlauf braucht den Developer-Modus. | **blockiert**: braucht Team und Provisioning Profile. | plans/04 Q5, Q7 |

## Zählung (Stand 25.11.2026)

Gezählt ist je Zelle der erste Status der Zeile. Zeilen, in denen nur ein Teil fehlt, zählen als **teilweise**, auch wenn dieser Teil **in Arbeit** ist; „in Arbeit“ zählt nur, wenn die ganze Zelle noch nicht existiert. Zellen mit „nicht vorgesehen“ zählen nicht mit. Web-only-Teile innerhalb einer umgesetzten Zeile (zum Beispiel Provider-Zugangsdaten) zählen nicht als eigene Zelle.

| Status | macOS | iOS |
| --- | --- | --- |
| umgesetzt | 25 | 28 |
| teilweise | 1 | 1 |
| in Arbeit | 0 | 0 |
| Web-only | 2 | 2 |
| blockiert (Team, App Group, APNs, Signierung) | 2 | 3 |
| zurückgestellt | 4 | 4 |
| verboten (Paymug, Auto-Update; kein Code) | 2 | 2 |
| Zellen gesamt | 36 | 40 |

Bei macOS sind keine Zeilen mehr in Arbeit; die einzige teilweise Zeile sind Passkeys und zwei Faktoren. Bei iOS ist die einzige teilweise Zeile ebenfalls Passkeys; der Konversationsmodus der Liste ist seit dem 25.11.2026 gebaut. Der Stand vom 24.11.2026 zählte macOS mit 21 umgesetzten und 4 teilweisen Zellen um eine Zelle zu niedrig; die Tabelle oben ist neu gezählt. Das Zählen von Hand ist anfällig; maßgeblich ist die Tabelle.

## Offene technische Validierung

Nicht alle Features sind über JMAP erreichbar. Die besonderen Web-Routen sind als schlüsselauthentifizierte `/api/v1`-Routen im Web-Repo gebaut (B-Pakete, `docs/native-api*.md` dort); die Apps nutzen sie mit dem Geräteschlüssel. Fehlende oder inkompatible Routen bleiben Backend-Aufgaben und werden nicht über Admin-Schlüssel umgangen.

**Web-only bleiben bewusst:** Passwort, Passkeys, TOTP, App-Passwörter, API-Schlüssel, Provider-Zugangsdaten, Branding ändern, Backup-Wiederherstellung und -Download, Primär-Admin übertragen.

Die Zuordnung zu Arbeitspaketen (M…, I…, B…) steht in `plans/01`, `plans/02` und `plans/05`.

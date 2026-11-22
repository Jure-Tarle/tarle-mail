# G. Gemeinsame Architektur und Schnittstellenentscheidungen

## Zweck

Dieses Dokument legt fest, welche späteren Bestandteile macOS und iOS teilen können. Es beschreibt **keine vorhandene Implementierung**. Der Mac-Plan wird zuerst fachlich freigegeben; die mobile Ableitung entscheidet über eigene UI-Muster.

## Geplante logische Schichten

1. **Produktmodell:** Accounts, physische Mailbox, JMAP-Mailbox, Ordnerrolle, Identität, Nachricht, Thread, Entwurf, Aktion, Kalendertermin, Booking-Event, Drive-Objekt, Agentauftrag.
2. **Netzwerkschicht:** JMAP-Session und standardkonforme Methoden, Tarle-spezifische REST-Clients nur für geprüfte Endpunkte.
3. **Authentifizierung:** Gerätepasswort-Flow mit MFA oder App-Passwort, Keychain, Scope-Prüfung, gerätegebundener Widerruf.
4. **Persistenz:** Cache für Text, Header, Anhänge-Metadaten, Suche, Sync-State und Offline-Outbox; genaue Speichertechnologie offen.
5. **Domänenlogik:** gemeinsames Verhalten für Nachrichten, Versand, Berechtigungen, Kalender und Dateifreigabe.
6. **Plattformoberfläche:** macOS-Navigation und Tastatur getrennt von iPhone-Gesten und iPad-Splitnavigation.
7. **Systemintegration:** Notifications, APNs, Share Sheet, Quick Look, Files, Dock, Menubar nach Plattform.

## API-Inventar und Risiken

| Aufgabe | Nachgewiesene Servergrundlage | Noch zu klären |
| --- | --- | --- |
| Mail-Anmeldung | `/jmap/session`, `/api/auth/device` | UX für MFA und alternative App-Passwörter |
| Mailboxen und Rechte | `Mailbox/get`, `Identity/get` | Gemeinsame und delegierte Rollen in UI |
| Nachrichten | `Email/query`, `Email/get`, `Email/changes`, `Email/set` | Grenzen optionaler JMAP-Methoden |
| Versand | `Email/set`, `EmailSubmission/set` | Outbox-Idempotenz, Draft-Lebenszyklus |
| Push | `/api/mobile/push` | APNs, genaue Auth und Payload |
| Kalender | `/api/calendar/events` | Auth mit `calendar:read`/`calendar:write` |
| Booking | `/api/booking` | Web-Session vs. nativer Key-Zugang |
| Drive | `/api/drive` | Scope und fremde File-Berechtigungen |
| Agenten und MCP | `/api/agent`, `/mcp` | Consent, Streaming, Key-Scope |
| Administration | `/api/v1`, `/api/admin` | Klare Privileggrenzen |

## Verbindliche Entscheidungen vor Implementierung

1. Native API-Sicherheit für Kalender, Booking, Drive und KI: keine Annahme, dass JMAP-Key automatisch REST-Scopes besitzt.
2. Architektur der Offline-Synchronisation: Sync-State, Cache, Konfliktauflösung und Verlässlichkeit von Send-Bestätigungen.
3. Gewählte iOS- und macOS-Minimalversionen nach Testmatrix und aktuellem Xcode.
4. Abgrenzung zwischen gemeinsamem Swift-Code und eigenständigen Plattformansichten.
5. Ob ein Rust-Core nötig ist: ohne geklärte Lizenz und Kompatibilität **nicht importieren**.
6. Benennung von Bundle-IDs, Datencontainer, App-Gruppen und Push-Identitäten.
7. Vorgehen für Änderungen am Web-Fork: Schnittstellenänderung führt zu neuer dokumentierter Funktionsanalyse beider Plattformen.

## Fachliche Grenzfälle

Senden bei Timeout, parallele Entwurfsänderungen auf Mac und iPhone, Mailboxrechte beim Kontowechsel, Löschen aus dem Trash, Wiederherstellung von Offline-Aktionen, Kalender-Serienänderungen, Ablauf von Freigabelinks, APNs-Tokenrotation, MFA-Neuanmeldung, zurückgenommene API-Scopes.

## Fertigstellung dieser Planung

Die Architektur gilt erst als vollständig dokumentiert, wenn für jede geplante Funktion der Netzwerkweg, die Berechtigung, die Modelle, das lokale Verhalten, die Plattforminteraktionen und die Abnahmetests feststehen. **Keine Implementierung in diesem Repository-Auftrag.**
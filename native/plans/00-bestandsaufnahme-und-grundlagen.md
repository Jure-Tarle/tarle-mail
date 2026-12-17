# P0. Bestandsaufnahme und gemeinsamer Produktauftrag

## Ziel und Liefergegenstand

Diese Phase liefert eine vollständig überprüfbare Beschreibung, was aus dem bestehenden Tarle Mail Webprojekt als native App werden soll. Die Phase liefert ausschließlich Dokumentation und Entscheidungen, keine Anwendung.

Die beiden späteren Produkte heißen **Tarle Mail für macOS** und **Tarle Mail für iOS und iPadOS**. Beide bedienen denselben Tarle-Mail-Server und folgen derselben fachlichen Logik. Die Oberflächen müssen sich je Plattform nativ verhalten.

## Geprüfte Quellen und Stichtag

Stand der Bestandsaufnahme: 21.11.2026.

1. **Tarle Mail Web**, Commit `23a2df6100047846dd4869b7db96c5ae6100d324`: https://github.com/Jure-Tarle/tarle-mail
2. **Mailflare macOS**, Commit `7f9ef24012cd4af4c4bff99c08d959e85e6b227e`: https://github.com/hieunc229/mailflare-macos
3. **Mailflare Core**, Rust-Projekt mit mobilen Swift-Bindings: https://github.com/hieunc229/mailflare-core
4. Tarle Mail `README.md`, `NOTICE.md`, `docs/api.md`, `docs/access.md`, `docs/providers.md`, `src/lib/jmap/`, `src/app/api/`, `src/app/(dashboard)/`, `src/app/(calendar)/`, `src/app/(drive)/`, `src/app/(settings)/`, `src/app/(admin)/`.
5. Mailflare macOS `README.md`, `Mailflare/Views/`, `Mailflare/Models/`, `Mailflare/Store/`.

Vor einer späteren Umsetzung Quellen gegen den dann aktuellen Stand vergleichen; diese Commit-Referenzen sind eine Momentaufnahme.

## Was Tarle Mail im Vergleich zum Upstream bewusst verändert

1. Marke und Identität wurden zu Tarle Mail geändert. Logo, Startseite, Konfiguration, Worker-Name, Teile des Codes und Dokumentation sind angepasst. Migrationsnamen sowie Teile des mobilen Push-Protokolls tragen absichtlich noch ursprüngliche Mailflare-Bezeichner.
2. **Die Paymug-Lizenzprüfung und die Aktivierung wurden entfernt.** Das Projekt behandelt alle Team-Funktionen als verfügbar. Dieser Mechanismus darf in keinem nativen Client zurückkehren.
3. **Das automatische One-Click-Update, das den Fork durch Upstream-Dateien ersetzt, wurde deaktiviert.** Updates sollen ausschließlich kontrolliert und nach Prüfung der eigenen Änderungen erfolgen.
4. Zusätzliche Funktionalitäten aus OpenInbox und eigene Cloudflare-Access-Sicherung sind ergänzt. Nach `NOTICE.md` stammen Teile der Provider-, BIMI-, Domain-Health-, Usage- und Command-Palette-Funktionen aus OpenInbox unter MIT-Lizenz.

Das ist keine Behauptung, dass ein Drittanbieter-Lizenzserver umgangen werden soll. Hier werden die ausdrücklich im eigenen Server-Fork dokumentierten Produktentscheidungen respektiert. Herkunft und Lizenzauflagen übernommener Komponenten bleiben zu prüfen.

## Inventar der Funktionsbereiche

### Mail und Kommunikation

Postfächer pro Domain, geteilte Postfächer, Aliases, Catch-all, mehrere Absenderidentitäten, Ordner, Threads, Entwürfe, Antworten, Weiterleiten, Spam, Archiv, Suche, Lesestatus, Regeln, Filter, Labels, Snooze, geplanter Versand, Rückgängig-Senden, Follow-ups, Templates und Auto-Reply. Mehrere Versandprovider und providerabhängige Grenzen sind serverseitig.

### Weitere Tarle-Mail-Produkte

Kalender mit Terminserien, Einladungen, Zeitzonen und Teilnehmern, Booking mit Verfügbarkeiten, Drive mit Ordnern, Upload, Vorschau und Freigaben, KI-Assistent mit Bestätigungspfaden und MCP.

### Administration

Domains und DNS, Benutzer, Postfächer, Rechte, Branding, Spamfilter, Providerkonfiguration, Usage, Audit-Logs, Backups, Webhooks, API-Schlüssel und Sicherheitsoptionen.

## Verbindliche Priorisierung

**Priorität 1, erste nutzbare Mail-App:** Anmeldung, Kontowechsel, Mailboxen, Nachrichtenliste, Thread, Lesen, Suche im Basisumfang, Senden, Antwort, Weiterleitung, Entwürfe, Verschieben, Löschen, Anhänge, Fehlerzustände und Schutz der Anmeldedaten.

**Priorität 2, vollständige Mail-Erfahrung:** Offline-Sync, Push, Suche mit Filtern, Snooze, Scheduled Send, Undo Send, Vorlagen, Aliases, Rechte geteilte Postfächer, Signaturen und umfangreiche Einstellungen.

**Priorität 3, Tarle-Mail-Suite:** Kalender, Booking, Drive, Kontakte, KI und MCP.

**Priorität 4, administrativer Bereich:** Domains, Provider, Routing, Audit, Backups, Team- und Systemfunktionen, abhängig von freigegebenen API-Schnittstellen.

Die Prioritäten sind Vorschläge für die spätere Implementierungsreihenfolge, keine Entscheidung, wesentliche bestehende Web-Funktionen dauerhaft wegzulassen.

## Analyseaufgaben vor dem ersten Design

1. Für jeden Bereich die Web-Navigation, die tatsächlichen Datenmodelle, Berechtigungsstufen und Serverrouten erfassen.
2. Für jede Interaktion klären, ob JMAP, REST oder ein bisher nur sessiongebundener Web-Endpunkt verwendet wird.
3. Die Mac-Referenz nach Sidebar, Mail-Liste, Lesebereich, Suche, Composer, Settings und KI-Panel untersuchen.
4. Gestaltungsentscheidungen aus dem Tarle-Mail-Branding von bloßen CSS-Effekten trennen.
5. Die Funktionsmatrix in `docs/FEATURE_PARITY.md` um fehlende Endpunkte und offene Serverarbeiten ergänzen.
6. Das macOS-Screeninventar vor der iOS-Ableitung freigeben.
7. Design- und Sicherheitskriterien vor dem Implementierungsauftrag bestätigen.

## Artefakte der Phase

Funktionsmatrix, verbindliche Non-Goals, Schnittstellenrisiken, Referenzscreens pro Plattform und eine Liste offener fachlicher Entscheidungen.

**Abnahme:** Jede wichtige Web-Funktion ist einem geplanten Mac- und iOS-Workflow oder einer ausdrücklich offenen Entscheidung zugeordnet. Keine Paymug-Prüfung und kein destruktives Upstream-Update in irgendeinem Plan. Keine Implementierung.
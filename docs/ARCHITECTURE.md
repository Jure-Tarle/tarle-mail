# Geplante Architektur und Entscheidungsgrundlagen

## Produktbeziehung

```text
Tarle Mail Web (Funktionen, Branding, Backend-Vertrag)
               |
      gemeinsames Funktionsmodell
               |
     +---------+---------+
     |                   |
macOS-Konzept        iOS-Konzept
Mailflare-Mac-UX     iPhone-spezifische Navigation
     |                   |
     +------ shared -----+
               |
JMAP für Mail + geprüfte Tarle-Mail-REST-APIs
               |
         Tarle Mail Server
```

Das ist **eine Planzeichnung**, keine implementierte Anwendung.

## Geplante technische Entscheidungen

| Thema | Entscheidung | Begründung |
| --- | --- | --- |
| Plattformen | Separate native macOS- und iOS-App | Plattformtypische Navigation und Interaktion |
| Sprache | Swift mit SwiftUI | Native Apple-Systemkomponenten |
| Repository | Ein Monorepo | Gemeinsame Modelle, Tests und Dokumentation |
| Mail-Protokoll | JMAP RFC 8620/8621 | Tarle Mail stellt `/jmap/session`, `/jmap/api` bereit |
| Tarle-spezifische Funktionen | Zusätzlich REST/MCP nach Berechtigungsprüfung | Kalender, Drive und Booking sind kein JMAP-Mail-Standard |
| Schlüssel | Apple Keychain | Kein Klartext in UserDefaults oder Git |
| Offline-Synchronisation | Als eigenes, später zu entwerfendes Subsystem | Konflikte und Outbox benötigen definiertes Verhalten |
| Desktop-UX | Mailflare macOS als Referenz | Sidebar, E-Mail-Liste, Lesebereich, Composer |
| Design | Tarle-Mail-Branding, Apple HIG | Visuelle Identität plus native Bedienung |
| Mailflare Rust Core | Zunächst **keine Übernahme geplant** | Lizenzklärung und Fit zur Tarle-Mail-API offen |
| Installation | Persönliches Apple Developer Team, Xcode/optional Ad hoc | Private Nutzung ohne App Store möglich |

## Trennung der Verantwortung

Gemeinsame Domainmodelle werden später geplant für MailAccount, Postfach, Nachricht, Thread, Identität, Sendeauftrag, Kalendertermin, Buchung und Drive-Datei. Plattformansichten bleiben getrennt, wenn unterschiedliche Navigationsmuster oder Systemfunktionen erforderlich sind.

Der Server ist Quelle der Wahrheit für Berechtigungen und Versandstatus. Eine lokale Datenbank ist nur Cache. Ein fehlender oder verzögerter Sendestatus darf niemals ohne Idempotenzprüfung zum Doppelversand führen.

## Besondere Tarle-Serverregeln

Die JMAP-Session meldet Mail, Submission und Core. Die JMAP-Schnittstelle implementiert nicht alle optionalen Methoden. Beispielsweise `Email/queryChanges` und `Identity/changes` sind nicht voll nutzbar; deshalb dürfen spätere Clients nicht auf alle Standardoptionen vertrauen.

Das Tarle-Mail-JMAP-Modell hat Hauptpostfächer und Unterordner, etwa `<mailbox-id>~inbox` und `<mailbox-id>~drafts`. Geteilte Postfächer unterliegen Rechteprüfungen. Antworten, Entwürfe und Submission müssen an die echte API angepasst werden.

## Entscheidungsstand

Die zuvor offenen Architekturentscheidungen (Transport, Persistenz, Deployment Targets, REST-Authentifizierung, APNs) sind am 22.11.2026 in `plans/03-gemeinsame-architektur.md` (Abschnitt 1) und `plans/05-server-erweiterungen.md` entschieden. Verbleibende offene Punkte stehen dort jeweils im letzten Abschnitt.

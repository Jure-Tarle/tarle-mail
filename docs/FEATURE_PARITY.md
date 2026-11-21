# Funktionsmatrix: Tarle Mail Web zu den nativen Apps

Die Web-App [tarle-mail](https://github.com/Jure-Tarle/tarle-mail) ist maßgeblich. M0 bedeutet Quellcode im Anfangsprojekt, **keine erfolgreiche Apple-Geräteabnahme**.

| Funktion | Serververtrag | Status |
| --- | --- | --- |
| JMAP-App-Passwort und Postfachanmeldung | /jmap/session | M0 |
| Inbox, Ordner, geteilte Mailboxen | Mailbox/get | M0 teilweise |
| Nachrichtentext, Kennzeichnung gelesen | Email/get, Email/set | M0 |
| Nachrichtensuche und Pagination | Email/query | M0 einfach, M1 erweitern |
| Senden als berechtigte Identität | Identity/get, Email/set, EmailSubmission/set | M0 nur Plaintext, E2E-Test ausstehend |
| Antworten, Cc/Bcc, Forward | JMAP | M1 |
| Anhänge, HTML, sichere Bildanzeige | JMAP Upload/Download | M1 |
| Offline-Sync, Outbox und Push | JMAP changes, /api/mobile/push | M1 |
| Mehrere Konten, Themen, i18n | Native UI | M1 |
| Snooze, geplanter Versand, Undo Send | Tarle-Mail-API | M2 |
| Vorlagen, Filter, Routing, Follow-ups | Tarle-Mail-API | M2 |
| Kalender, Einladungen, Zeitzonen | /api/calendar/events | M2 |
| Öffentliche Booking-Seiten | /api/booking, /api/public/booking | M2 |
| Drive, Sharing | /api/drive | M2 |
| MCP und KI-Assistent | /mcp, AI-Routen | M2 |
| BIMI, Provider-Fallback, Rate Limits | serverseitig | Muss berücksichtigt werden |
| Admin, DNS, Usage, Audit, Backup | /api/v1 und weitere | M2 nach Rechteprüfung |
| Paymug-Lizenzcheck | Im Fork entfernt | **Darf nicht eingeführt werden** |
| One-Click-Upstream-Update | Im Fork entfernt | **Darf nicht eingeführt werden** |

Kriterien: Auf Mac und iPhone gleicher JMAP-Server und eigene Device-Keys; Nachrichten lesen, Ordner wechseln und Testmail senden; Schutz vor Doppelversand und keine ungewollten Netzwerkzugriffe. Bei M2 ist jede erweiterte Route gesondert auf Scopes und Nutzbarkeit mit nativen Credentials zu prüfen.
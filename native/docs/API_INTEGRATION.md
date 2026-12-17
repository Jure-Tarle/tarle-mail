# Geplante Schnittstellenintegration

Dieses Dokument ist ein **API-Inventar** aus der Planungsphase. Die Clients sind seit 22.11.2026 im Package `shared/TarleMailKit` gebaut (`TMJMAP`, `TMAuth`, `TMServerAPI`); die nativen `/api/v1`-Routen des Servers stehen in `docs/api.md` des Web-Repos. Quellen: Tarle Mail `docs/api.md`, `docs/access.md`, `src/lib/jmap/` und die jeweils benannten Serverrouten.

## Mail über JMAP

Discovery: `/.well-known/jmap` beziehungsweise `GET /jmap/session`.

API: `POST /jmap/api` nach JMAP RFC 8620/8621.

JMAP Session: `urn:ietf:params:jmap:mail` und `urn:ietf:params:jmap:submission`, API-URL, Account-ID, Blob-Upload und -Download.

Im Server vorhanden: `Mailbox/get`, `Mailbox/query`, `Mailbox/changes`, `Mailbox/set`, `Email/get`, `Email/query`, `Email/changes`, `Email/set`, `Identity/get`, `EmailSubmission/set` und weitere Methoden. Einzelne optionale Methoden melden nur `cannotCalculateChanges` oder `unknownMethod`. Vor dem Cliententwurf die tatsächlichen Limitierungen vollständig erfassen.

Tarle-Mail-spezifische Zuordnung: Postfach `<mailbox-id>`, Systemrolle `<mailbox-id>~inbox` oder `<mailbox-id>~drafts`; Absenderidentität `<mailbox-id>~<email>`. Die App muss Rechte auf der tatsächlichen Identität und dem Postfach überprüfen lassen.

Mailversand basiert auf Entwurfserstellung, anschließend Submission. Nach unklarer Serverantwort ist eine idempotente Wiederaufnahme zu planen.

## Anmeldung

Alternativen:
1. JMAP-App-Passwort aus der Tarle-Mail-Weboberfläche.
2. `POST /api/auth/device`, mit Device-Key und optionaler MFA-Challenge; `DELETE` dient dem Widerruf des Geräteschlüssels.

**Nicht annehmen:** Ein Device-Key, der `jmap` als Scope besitzt, hat automatisch Zugang zu Kalender, Drive, Booking oder Administration.

## Zusätzliche Server-APIs

| Bereich | Bekannte Route | Zu prüfender Punkt |
| --- | --- | --- |
| Kalender | `/api/calendar/events` | `calendar:read`, `calendar:write`; Einladungsrechte |
| Booking | `/api/booking` | Sessionauth oder geeignete native Tokenauth |
| Drive | `/api/drive` | Ordnerrechte, Upload/Download, externe Token |
| Kontakte | `/api/contacts` | Auth und Suche |
| AI | `/api/agent` | Auth, Modellkonfiguration und Freigaben |
| MCP | `/mcp` | Scopes und gefährliche Aktionen |
| Admin | `/api/v1` und `/api/admin` | Admin-Scope strikt getrennt |
| Push | `/api/mobile/push` | Gerätebindung, APNs, Payload |

Die bloße Existenz der Route beweist **nicht**, dass sie über ein natives App-Passwort aufgerufen werden darf. Vor Umsetzung einen Vertrag pro Route erstellen: Methode, Body, Antwort, Fehler, Auth-Scope, Rate-Limit, Plattform-Use-Case, Offlineverhalten, Testfall.

## Cloudflare Access

Die Weboberfläche kann durch Cloudflare Access geschützt sein. Laut `src/lib/security/access-bypass.ts` haben JMAP, mobile Push-Endpunkte und Device-Login gesonderte Bypass-Regeln. Dieser Bypass ersetzt niemals den eigenen API-Key oder eine serverseitige Berechtigungsprüfung.

## Quellen

- https://github.com/Jure-Tarle/tarle-mail/blob/main/docs/api.md
- https://github.com/Jure-Tarle/tarle-mail/blob/main/docs/access.md
- https://github.com/Jure-Tarle/tarle-mail/blob/main/src/lib/jmap/handler.ts
- https://github.com/Jure-Tarle/tarle-mail/blob/main/src/app/api/auth/device/route.ts
- https://github.com/Jure-Tarle/tarle-mail/blob/main/src/lib/security/access-bypass.ts
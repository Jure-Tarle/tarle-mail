# B. Server-Erweiterungen im Web-Repo für die nativen Apps

**Status:** Bauplan. Umsetzung im Repository `Jure-Tarle/tarle-mail` (lokal `~/VSCode/mail-tarle`) auf einem eigenen Branch, jedes Paket einzeln geprüft und gemergt. Keine Änderung an diesem Planungs-Repo-Code.

**Umsetzungsstand 24.11.2026:** B0–B9 und B11–B14 sind im Web-Repo gebaut; von B10 sind Dokumentation (`docs/api.md`) und der Bypass-Test erledigt, der Push-Versand ist offen und braucht APNs-Schlüssel und Team des Projektinhabers. Siehe `docs/ROADMAP.md`. Dieser Plan bleibt die Anforderung.

**Entscheidung des Projektinhabers (22.11.2026):** Der Server wird erweitert, damit Drive, Nutzerverwaltung und die Tarle-spezifischen Mailfunktionen mit dem Geräteschlüssel nutzbar werden. Cloudflare Access ist auf der Instanz aktiv.

## 1. Ausgangslage

- Die Weboberfläche nutzt ausschließlich Session-REST (`/api/messages`, `/api/drive`, `/api/accounts`, `/api/admin`, `/api/settings` …). Diese Routen akzeptieren ein Session-Cookie oder ein Session-Token als Bearer, aber **keinen** `ep_`-Schlüssel (`src/lib/auth/cookies.ts:11-28`).
- Cloudflare Access lässt diese Routen ohne Access-JWT nicht durch. Durchgelassen werden u. a. `/api/v1`, `/jmap`, `/api/mobile`, `/api/auth/device` (`src/lib/security/access-bypass.ts:56`).
- Vorhandene v1-Routen: `send`, `messages` (Scopes `send`, `read`) sowie Admin `accounts`, `mailboxes`, `domains`, `storage` (Admin-Schlüssel, nur selbst angelegte Konten).
- Der Geräteschlüssel trägt nur `jmap`.

## 2. Architekturprinzip

1. **Alle neuen nativen Routen liegen unter `/api/v1/…`.** Damit ist keine neue Cloudflare-Access-Ausnahme nötig; der Bypass-Test (`tests/access-bypass.test.mjs`) wird nur um Beispiele ergänzt.
2. **Gleiche Fachlogik wie die Web-Routen.** Jede v1-Route ist eine dünne Hülle: Schlüssel prüfen, Nutzer laden, dann dieselbe Servicefunktion bzw. dieselbe Rechteprüfung wie die Session-Route aufrufen (`canManageUsers`, `isPrimaryAdmin`, `getMailboxAccess` usw.). Wo Logik heute im Route-Handler steckt, wird sie zuerst in `src/lib/…` herausgezogen, ohne Verhalten zu ändern.
3. **Scopes begrenzen, Rollen entscheiden.** Ein Scope erlaubt nur den Zugang zu einem Bereich; ob der Nutzer die Aktion darf, entscheidet weiterhin seine Rolle. Ein Admin-Scope auf einem Nicht-Admin-Konto bewirkt nichts.
4. **Sicherheitskritische Kontoänderungen bleiben in der Web-App:** eigenes Passwort, Passkeys, TOTP einrichten/entfernen, App-Passwörter und API-Schlüssel erzeugen, Backup-Wiederherstellung, Eigentümerwechsel des Primär-Admins. Die Apps verlinken dorthin.
5. **Der langlebige Geräteschlüssel trägt nie Admin-Rechte.** Die Invariante aus `src/lib/auth/device-keys.ts:10` („never carry admin scopes“) bleibt bestehen. Admin-Zugriff läuft über ein kurzlebiges, an den Geräteschlüssel gebundenes **Admin-Token** (B2), das Passwort und zweiten Faktor verlangt. Ein gestohlener Geräteschlüssel gibt damit keinen dauerhaften Admin-Zugang.
6. **Step-up** für Admin-Aktionen, die im Web einen `stepUpToken` verlangen, folgt nativ demselben Vertrag wie `POST /api/auth/step-up` (Passwort immer, Code bei `requireSecondFactor`, feste `action`, optional `targetUserId`), nur an die Schlüssel-ID statt an den Session-Hash gebunden (B2).

## 3. Neue Scopes

| Scope | Erlaubt | Vergabe an Geräteschlüssel |
| --- | --- | --- |
| `jmap` | JMAP, `/api/mobile/*` (unverändert) | immer |
| `mail:extras` | Snooze, geplanter Versand, Follow-ups, Vorlagen, Notizen, Abmelden von Newslettern, Absender-Details | immer |
| `settings` | eigene Einstellungen: Profil, Zeitzone, Signaturen, Auto-Reply, Weiterleitung, Postfachregeln, Remote-Inhalte, Spam, Papierkorb-Aufbewahrung, Compose-Optionen, eigene Geräte | immer |
| `contacts` | Kontakte, Sperrliste | immer |
| `drive` | Drive des Nutzers, Freigaben | wenn `driveEnabled` |
| `admin:users` | Konten, Postfächer, Freigaben, Aliase | **nie** auf dem Geräteschlüssel; nur im Admin-Token (B2) für Rolle `admin` mit `canManageUsers` |
| `admin:domains` | Domains, DNS-Status, Domain-Routing, Provider-Zuordnung, BIMI | nur im Admin-Token, Rolle `admin` mit `canManageDomains` |
| `admin:system` | Allgemeine Einstellungen, Provider-Limits, Usage, Audit, Aktivität, Webhooks, Backups (ohne Restore) | nur im Admin-Token, Primär-Admin |

Die Liste wird in `src/lib/api/scopes.ts` als `NATIVE_SCOPES` geführt. Admin-Scopes werden bei jedem Request zusätzlich gegen die aktuelle Rolle geprüft, damit eine spätere Rechteentziehung sofort wirkt. Eine Beförderung zum Admin nach dem Login braucht keinen neuen Geräteschlüssel, nur ein neues Admin-Token.

**App-Passwort-Weg:** Konten, die nur Passkeys als zweiten Faktor haben, können den Gerätelogin nicht nutzen und melden sich mit einem App-Passwort an. Das ist ein `legacy`-Schlüssel mit genau `["jmap"]`, gegebenenfalls auf bestimmte Postfächer beschränkt (`src/app/api/api-keys/route.ts:53-67`). Auf diesem Weg gibt es **nur JMAP-Mail**: keine Extras, Einstellungen, Kontakte, Drive oder Verwaltung. Die Apps blenden diese Bereiche aus und erklären warum. Eine spätere Erweiterung (App-Passwort mit wählbaren Scopes im Web) ist ein offener Punkt.

## 4. Arbeitspakete

Format: **Abhängig von**, **Pfade** (im Web-Repo), **Umfang**, **Akzeptanz**, **Prüfung**. Standardprüfung jedes Pakets: `npm run lint`, `node --test tests/<neue Tests>.test.mjs`, bei Bedarf `npm run test:e2e`.

### B0. Native Authentifizierung als Baustein

- **Pfade:** `src/lib/api/native-auth.ts` (neu), `tests/native-auth.test.mjs`
- **Umfang:** `authenticateNativeRequest(env, request, scope)` → `{ user, key }` oder 401/403 JSON. Nimmt Bearer/Basic `ep_`-Schlüssel (über `authenticateApiRequest`), prüft Schlüssel nicht deaktiviert, Konto nicht deaktiviert oder gelöscht, Scope vorhanden, bei `admin:*` ein gültiges Admin-Token (Header `X-Tarle-Admin-Token`, B2) und die aktuelle Rolle. Postfachbeschränkungen des Schlüssels (`mailboxIds` bei `mailboxScopeEnabled`, `key-auth.ts:33-35`) werden an alle nachgelagerten Rechteprüfungen weitergegeben, sodass ein beschränkter Schlüssel nie mehr Postfächer sieht als über JMAP. Zusätzlich prüfen und dokumentieren, ob JMAP-Email-IDs mit den Nachrichten-IDs der REST-Routen identisch sind (Hinweis: `messageBlobId` = `msg~<messageId>` in `src/lib/jmap/ids.ts`); falls nicht, eine Abbildungsfunktion bereitstellen.
- **Akzeptanz:** 1. Tests für fehlenden Header, falschen Schlüssel, widerrufenen Schlüssel, deaktiviertes Konto, fehlenden Scope, Admin-Scope bei Nicht-Admin, Admin-Route ohne oder mit abgelaufenem Admin-Token, postfachbeschränkten Schlüssel. 2. ID-Gleichheit belegt oder Abbildung getestet.

### B1. Erweiterte Scopes und Gerätelogin

- **Abhängig von:** B0
- **Pfade:** `src/lib/api/scopes.ts`, `src/lib/auth/device-keys.ts`, `src/app/api/auth/device/route.ts`, `src/lib/validators.ts`, `src/app/api/v1/me/route.ts` (neu), Geräteliste in `src/components/settings/device-settings.tsx`
- **Umfang:** Gerätelogin nimmt optional `scopes: string[]` an; der Server vergibt die Schnittmenge aus Anfrage und den Nicht-Admin-Scopes aus Abschnitt 3 (ohne Angabe: `jmap` wie bisher, damit bestehende Clients unverändert laufen; `admin:*` wird hier immer verworfen). Antwort enthält zusätzlich `scopes`. Neue Route `GET /api/v1/me` (Scope `jmap`): Nutzer-ID, E-Mail, Name, Rolle, `isPrimaryAdmin`, `canManageUsers`, `canManageDomains`, `driveEnabled`, `requireSecondFactor`, `totpEnabled`, Zeitzone, erteilte Scopes, Schlüsselart (`device`/`legacy`), Anhang-Richtlinie (`maxMb`, `cloudThresholdBytes` aus `/api/attachment-policy`), Liste der Postfächer mit Recht und Typ. Die Geräteliste in den Web-Einstellungen zeigt die Scopes jedes Geräts.
- **Akzeptanz:** 1. Alter Client ohne `scopes` bekommt exakt `["jmap"]`. 2. Eine Anfrage mit `admin:users` liefert einen Schlüssel ohne Admin-Scope (auch für Admins). 3. `GET /api/v1/me` spiegelt eine Rollenänderung beim nächsten Aufruf. 4. Widerruf über Web-Geräteliste macht den Schlüssel sofort ungültig. 5. Der Kommentar in `device-keys.ts` stimmt weiter mit dem Verhalten überein.

### B2. Admin-Token und Step-up

- **Abhängig von:** B0
- **Pfade:** `src/app/api/v1/me/admin-session/route.ts`, `src/app/api/v1/me/step-up/route.ts` (neu), `src/lib/webauthn/grants.ts` (Bindung um Schlüssel-ID erweitern), Tabelle für Admin-Tokens (Migration)
- **Admin-Token:** `POST /api/v1/me/admin-session` mit `{ password, code }`. Voraussetzungen: Geräteschlüssel der Art `device`, Rolle `admin`, **TOTP oder Recovery-Code zwingend** (auch wenn `requireSecondFactor` aus ist; ohne eingerichtetes TOTP kein nativer Admin-Zugang). Antwort `{ adminToken, scopes, expiresAt }` mit den Admin-Scopes, die der Rolle zustehen (Abschnitt 3). Laufzeit 12 Stunden, gebunden an die Schlüssel-ID und die `securityVersion` des Nutzers; ungültig bei Widerruf des Geräteschlüssels, Passwortänderung, Rollenentzug oder `DELETE /api/v1/me/admin-session`. Rate-Limit wie Login.
- **Step-up:** `POST /api/v1/me/step-up` mit exakt dem Body von `passkeyStepUpSchema` (`src/lib/validators.ts:164-169`): `{ password, code?, action, targetUserId? }`, `action` aus `stepUpActionSchema`, nativ zugelassen nur `admin.password_reset` und `admin.recovery_link`. Prüfung wie `src/app/api/auth/step-up/route.ts:18-52` (Passwort immer, Code bei `requireSecondFactor`), aber Grant gebunden an die Schlüssel-ID statt an den Session-Hash. Die v1-Routen aus B7 (`PATCH …/accounts/[id]` mit Passwort, `POST …/recovery`) lesen den Grant über dieselbe Prüffunktion, erweitert um die Schlüssel-ID.
- **Passkey-only-Admins:** kein nativer Admin-Zugang; die Apps verlinken auf die Web-Verwaltung.
- **Akzeptanz:** 1. Admin-Token ohne Code → 401; mit Code → Token mit rollengerechten Scopes. 2. Token nach Geräteschlüssel-Widerruf sofort ungültig. 3. Step-up-Grant funktioniert bei `PATCH /api/v1/admin/accounts/[id]` mit Passwortänderung; falsche `action` oder fremdes `targetUserId` → abgelehnt; Grant eines anderen Schlüssels → abgelehnt. 4. Falscher Code 401, Rate-Limit 429.

### B3. Mail-Extras

- **Abhängig von:** B0, B1
- **Pfade:** `src/app/api/v1/messages/[messageId]/…` (neu), `src/app/api/v1/scheduled/…`, `src/app/api/v1/templates/…`, `src/app/api/v1/follow-ups/…`
- **Umfang (Scope `mail:extras`):**

| Funktion | Neue Route | Entspricht Web-Route |
| --- | --- | --- |
| Snooze setzen/aufheben, Liste | `POST/DELETE /api/v1/messages/[id]/snooze`, `GET /api/v1/messages?view=snoozed` | `api/messages/[messageId]/snooze` |
| Geplanter Versand anlegen | `POST /api/v1/send` um `scheduledAt` erweitern (Identität, Empfänger, Inhalt, Anhänge als JMAP-Blob-IDs) | `api/send` mit `scheduledAt` |
| Geplant: Liste, Umplanen, Abbrechen, Jetzt senden | `GET /api/v1/scheduled`, `POST /api/v1/messages/[id]/reschedule`, `…/cancel-schedule`, `…/send-now` | gleichnamige Routen |
| Follow-ups | `GET/POST /api/v1/follow-ups`, `PATCH/DELETE /api/v1/follow-ups/[id]`, `POST /api/v1/messages/[id]/follow-up` | `api/follow-ups`, `api/messages/[id]/follow-up` |
| Vorlagen | `GET/POST /api/v1/templates`, `PATCH/DELETE /api/v1/templates/[id]` | `api/templates` |
| Notizen zur Konversation | `GET/POST /api/v1/messages/[id]/notes`, `PATCH/DELETE …/notes/[noteId]` | `api/messages/[id]/notes` |
| Newsletter abmelden | `POST /api/v1/messages/[id]/unsubscribe` | `api/messages/[id]/unsubscribe` |
| Absender-Prüfung (SPF/DKIM/DMARC), Spam-Score, BIMI-Logo | `GET /api/v1/messages/[id]/authentication`, `GET …/bimi-logo` | gleichnamige Routen |
| Anhang in Drive speichern | `POST /api/v1/messages/[id]/attachments/[attachmentId]/save-to-drive` (zusätzlich Scope `drive`) | gleichnamige Route |
| Ordnerzähler inkl. Snoozed/Scheduled | `GET /api/v1/messages/counts` | `api/messages/counts` |
| Öffnungen gesendeter Mails (falls in der Web-UI sichtbar, in B0 prüfen; sonst Web-only) | `GET /api/v1/messages/[id]/opens` | `api/messages/[id]/opens` |

- **Akzeptanz:** 1. Jede Route verhält sich bei gleichen Eingaben wie die Web-Route (Paritätstest, der beide aufruft). 2. Zugriff auf eine Nachricht eines fremden Postfachs ohne Recht → 404 wie im Web. 3. Geplanter Versand respektiert `send_as`/`send_on_behalf`.

### B4. Einstellungen

- **Abhängig von:** B0, B1
- **Pfade:** `src/app/api/v1/settings/…` (neu)
- **Umfang (Scope `settings`):** Profil und Avatar, Zeitzone, Compose-Optionen (Rückgängig-Verzögerung), Signatur und Auto-Reply je Postfach (`PATCH` auf die erlaubten Felder von `api/mailboxes/[id]` ohne Speicher- und Sendelimits), Weiterleitung, Postfach-Routing-Regeln (`api/routing-rules`), Remote-Inhalte, Spam-Einstellungen, Papierkorb-Aufbewahrung, Empfängeradressen, Postfach-Reihenfolge und -Farben, eigene Geräte auflisten und widerrufen, Tastaturkürzel-Map (für macOS), Anhang-Richtlinie (`GET /api/v1/settings/attachment-policy`, zusätzlich in `GET /api/v1/me`), Remote-Bild-Proxy (`GET /api/v1/remote-images?url=…` wie `api/remote-images`, damit „Externe Inhalte laden“ weder IP noch Gerät an den Absender verrät).
- **Nicht enthalten (Web-only):** Passwort, Passkeys, TOTP, App-Passwörter, API-Schlüssel, Import/Export.
- **Akzeptanz:** Paritätstests wie B3; Signatur-HTML wird serverseitig genauso bereinigt wie im Web.

### B5. Kontakte

- **Abhängig von:** B0, B1
- **Umfang (Scope `contacts`):** `GET/POST/PATCH/DELETE /api/v1/contacts`, Suche für die Empfängervervollständigung (`?q=`, Limit 20), Sperren/Entsperren (`/api/v1/contacts/block`), Avatar lesen.
- **Akzeptanz:** Autovervollständigung antwortet unter 300 ms für 5 000 Kontakte auf der lokalen Instanz.

### B6. Drive

- **Abhängig von:** B0, B1
- **Pfade:** `src/app/api/v1/drive/…` (neu); Wiederverwendung `src/lib/drive/*`
- **Umfang (Scope `drive`, Gate `driveEnabled` wie `src/lib/drive/auth.ts`):**

| Funktion | Route |
| --- | --- |
| Liste, Ansichten `my`, `shared`, `trash`, `attachments`, Suche, Typfilter | `GET /api/v1/drive/items?parent=&view=&q=&types=` |
| Ordnerbaum | `GET /api/v1/drive/folders` |
| Ordner anlegen | `POST /api/v1/drive/items` |
| Umbenennen, Papierkorb, Wiederherstellen | `PATCH /api/v1/drive/items/[id]` |
| Endgültig löschen | `DELETE /api/v1/drive/items/[id]` |
| Massenaktionen verschieben/Papierkorb/wiederherstellen/löschen | `POST /api/v1/drive/items/bulk` |
| Upload-Start (64 MiB Teile, Fortsetzen über Fingerprint) | `POST /api/v1/drive/upload` |
| Teil hochladen, abschließen, abbrechen | `PUT/POST/DELETE /api/v1/drive/upload/[id]` |
| Inhalt, Vorschau, Download mit Range | `GET /api/v1/drive/items/[id]/content` |
| Freigabe an Nutzer (view/edit) | `GET/POST/DELETE /api/v1/drive/items/[id]/shares` |
| Öffentlicher Link an/aus | `POST /api/v1/drive/items/[id]/link` |
| E-Mail-Anhänge in Drive verwalten | `POST /api/v1/drive/attachments`, `GET …/attachments/[id]/content` |
| Speicherbelegung | Teil der Listenantwort (`storageUsed`, `storageLimit`) |

- **Akzeptanz:** 1. Upload einer 200-MiB-Datei in Teilen, Abbruch nach Teil 2, Fortsetzen ab Teil 3. 2. Quota-Überschreitung → 413 wie im Web. 3. Nur Eigentümer darf teilen und endgültig löschen. 4. Download unterstützt `Range` und `ETag`.

### B7. Administration: Konten, Postfächer, Freigaben

- **Abhängig von:** B0, B1, B2
- **Pfade:** `src/app/api/v1/admin/accounts/…`, `src/app/api/v1/admin/mailboxes/…` (neu; die bestehenden `/api/v1/accounts` und `/api/v1/mailboxes` für Admin-API-Schlüssel bleiben unverändert)
- **Umfang (Scope `admin:users`):**

| Funktion | Route | Regel aus dem Web |
| --- | --- | --- |
| Konten auflisten inkl. Sitzplätze | `GET /api/v1/admin/accounts` | `requireTeamAdmin` |
| Konto anlegen (Benutzername, Domain, Passwort, Rolle, Aliase) | `POST /api/v1/admin/accounts` | Admin-Rolle vergeben nur Primär-Admin |
| Konto lesen/ändern (Name, Rolle, deaktiviert, Drive an/aus, Verwaltungsrechte, Weiterleitung) | `GET/PATCH /api/v1/admin/accounts/[id]` | Nicht-Primär-Admin ändert keine Admins |
| Passwort zurücksetzen | `PATCH …/[id]` mit `password` und `stepUpToken` | Sitzungen des Nutzers werden beendet; Passkey-only → 409 |
| Wiederherstellungslink (Passkey neu einrichten) | `POST /api/v1/admin/accounts/[id]/recovery` | Step-up |
| Konten löschen (weich) mit Übertragung, wiederherstellen | `DELETE /api/v1/admin/accounts`, `POST …/[id]/restore` | wie Web |
| Postfächer anlegen (persönlich/geteilt), ändern inkl. Speicher- und Sendelimit, löschen | `POST/PATCH/DELETE /api/v1/admin/mailboxes[/id]` | wie Web |
| Eigentum umstellen | `POST /api/v1/admin/mailboxes/[id]/ownership` | Primärpostfach → 409 |
| Freigaben geteilter Postfächer (`read_only`, `send_on_behalf`, `send_as`, `full_access`) | `GET/POST/DELETE /api/v1/admin/mailboxes/[id]/access` | `requireTeamSharingAdmin` |
| Aliase | `GET/POST/DELETE /api/v1/admin/mailboxes/[id]/aliases` | `canManage` |
| Speicherbelegung | `GET /api/v1/admin/mailboxes/[id]/storage` | wie Web |

- **Nicht enthalten:** Übertragung der Primär-Admin-Rolle (Web-only, irreversibel).
- **Lücke im Web, als offene Entscheidung:** Es gibt keine Route, mit der ein Admin TOTP eines anderen Nutzers zurücksetzt; nur der Wiederherstellungslink. Die Apps bieten deshalb nur den Wiederherstellungslink an.
- **Akzeptanz:** 1. Paritätstests gegen die Web-Routen. 2. Jede Mutation schreibt denselben Audit-Eintrag wie im Web. 3. Rechteentzug (Admin → Nutzer) sperrt den Scope beim nächsten Request.

### B8. Administration: Domains und Routing

- **Abhängig von:** B0, B1, B2 (Admin-Token)
- **Umfang (Scope `admin:domains`):** Domains auflisten, verbinden, prüfen (`check`), Details, `dnsSkipped` setzen, entfernen; DNS-Status und Health, Reparatur ausgewählter Einträge; Versand- und Empfangsprovider-Zuordnung lesen und umstellen (ohne Provider-Zugangsdaten), Fallback-Reihenfolge, Tracking-Host; Domain-Routing-Regeln (Catch-all ist eine Domain-Regel, `src/lib/email/routing.ts:54-58`); BIMI-Logo.
- **Nicht enthalten:** Eingabe von Provider-Zugangsdaten (Resend-Key, AWS, SMTP) – Web-only, weil Geheimnisse.
- **Akzeptanz:** Paritätstests; `MX_CONFLICT` (409) wird mit den betroffenen Einträgen zurückgegeben.

### B9. Administration: System

- **Abhängig von:** B0, B1, B2 (Admin-Token)
- **Umfang (Scope `admin:system`, nur Primär-Admin):** Allgemeine Einstellungen lesen/ändern (Anhanglimit, Drive-Kontingent, Standardlimits), Provider-Status und Tages-/Monatslimits (ohne Zugangsdaten), Usage, AI-Usage, Audit-Logs (Seitenweise, max. 200), Aktivität, Webhooks (anlegen, ändern, testen, Zustellungen, erneut zustellen, Secret rotieren), Backups auflisten, anlegen, löschen. Branding lesen.
- **Nicht enthalten:** Backup-Wiederherstellung, Backup-Download (große Datei mit allen Daten), Branding ändern – Web-only.
- **Akzeptanz:** Paritätstests; Nicht-Primär-Admin mit Admin-Rolle erhält 403.

### B10. Push-Betrieb und Abschlussprüfung

- **Abhängig von:** S0 (Projektinhaber setzt die APNs-Secrets in der Instanz), S10 (Client für den Gerätetest)
- **Umfang:** Gesetzte APNs-Secrets verifizieren; prüfen, dass `PUT /api/mobile/push` `deliverable: true` meldet; Test, dass eingehende Mail einen Push mit `enc` auslöst; macOS-Bundle-ID als zweites `topic` testen. Gesamtprüfung: `tests/access-bypass.test.mjs` um neue v1-Pfade ergänzt, alle neuen Routen in `docs/api.md` dokumentiert.
- **Akzeptanz:** Ein Testgerät erhält einen Push mit entschlüsselbarer Vorschau; `docs/api.md` beschreibt alle B-Routen.

### B11. Testdaten für native Vertrags- und E2E-Tests

- **Abhängig von:** B1 (für Scopes), sonst unabhängig
- **Pfade:** `scripts/seed-native-fixtures.ts` (neu, nur Entwicklung, verweigert in Produktion wie `api/seed`), Aufruf über `npm run db:seed:native`
- **Umfang:** Ergänzt den vorhandenen Seed (`seedDemoData`, nur `admin@example.com` als Primär-Admin) um: normalen Nutzer, Admin mit delegierten Rechten (`canManageUsers`, ohne `canManageDomains`), Nutzer mit TOTP und `requireSecondFactor` (fester TOTP-Seed für Tests), Nutzer mit nur Passkey, deaktivierten Nutzer, je ein geteiltes Postfach pro Rechtestufe (`read_only`, `send_on_behalf`, `send_as`, `full_access`) für den normalen Nutzer, Aliase, Postfach mit eigenen Ordnern und 500 Testmails inklusive HTML, Anhängen, Threads und Tracking-Pixeln, Drive-aktivierten Nutzer mit Ordnern, Freigaben und einer Datei über 64 MiB, Domain mit Routing-Regeln und Catch-all, Vorlagen, Snooze und geplantem Versand. Schreibt alle Zugangsdaten als JSON auf stdout.
- **Akzeptanz:** 1. Zweimal ausführbar mit gleichem Endzustand. 2. Jede in den App-Plänen genannte Testvoraussetzung ist abgedeckt (Checkliste im Skriptkopf).

### B12. Client-`Message-ID` bei JMAP-Entwürfen speichern

- **Abhängig von:** –
- **Pfade:** `src/lib/jmap/emails.ts` (createDraft), `src/lib/email/send.ts` (gesendete Kopie)
- **Umfang:** `Email/set` create übernimmt einen vom Client gesetzten `messageId`-Header und speichert ihn; die gesendete Kopie behält ihn. Damit findet der Client nach einer verlorenen Antwort seine Mail per Header-Filter wieder (Fund aus T18, 22.11.2026).
- **Akzeptanz:** `Email/query` mit `header: ["Message-ID", <id>]` findet Entwurf und gesendete Kopie; bestehende Sendetests grün.

### B13. Korrekturen aus den Live-Vertragstests

- **Abhängig von:** B11
- **Umfang:** (1) `seed-native.ts` bindet pro Statement höchstens 100 Variablen (workerd-D1-Grenze): Mehrzeilen-Inserts in Blöcke teilen. (2) Große Testdatei unter workerd mit fester Länge hochladen oder dort überspringen. (3) JMAP-Hauptpostfach zählt Vorlagen und eingeplante Sendungen nicht mit (`Mailbox/get totalEmails`, `Email/query total`).
- **Akzeptanz:** `scripts/contract-server.sh start` seedet die unveränderte Instanz; Gesamtzahl im Testpostfach = 500.
- **Bewusst nicht geändert:** Gerätelogin antwortet bei Passkey-only-Konten mit 401 statt eines Passkey-Hinweises, um keine Konten offenzulegen. Die Apps zeigen den App-Passwort-Hinweis bei jedem „Zugangsdaten falsch“.

## 5. Reihenfolge

```text
B0 → B1 ─┬─ B11
         ├─ B3, B4      (früh: werden ab macOS M3 gebraucht)
         ├─ B5
         ├─ B6
         └─ B2 ─┬─ B7
                ├─ B8
                └─ B9
S10 + S0 → B10
```

B3–B6, B8 und B9 berühren getrennte Routenordner und können parallel umgesetzt werden; gemeinsame Änderungen an `scopes.ts` und `validators.ts` landen ausschließlich in B1, die Grant-Erweiterung ausschließlich in B2.

## 6. Kopplung an die App-Etappen

| App-Etappe | Benötigt |
| --- | --- |
| M0 / I0 Testumgebung | B11 |
| M2 / I2 Anmeldung | B0, B1 (ohne B1 funktionieren nur Mail-Kernfunktionen) |
| M3 / I3 Lesen | B3 (Zähler, In Drive speichern ab B6), B4 (Remote-Inhalte, Bild-Proxy) |
| M4 / I4 Organisieren | B4 (Ordnerfarben, Reihenfolge) |
| M5 / I5 Verfassen | B3 (Vorlagen, geplanter Versand), B4 (Signaturen, Anhang-Richtlinie), B5 (Vervollständigung), B6 (Drive-Link für große Anhänge) |
| M6 / I6 Tarle-Mailfunktionen | B3, B4, B5 |
| M8 / I8 Drive | B6 |
| M9 / I9 Administration | B2, B7, B8, B9 |
| M7 / I7 Push | B10 |

## 7. Offene Punkte

| Punkt | Vorschlag |
| --- | --- |
| Admin-Reset von TOTP für andere Nutzer fehlt im Web | Erst im Web entscheiden; Apps übernehmen dann |
| App-Passwörter tragen nur `jmap`; Passkey-only-Nutzer bekommen nativ nur Mail | Später: App-Passwort mit wählbaren Nicht-Admin-Scopes in der Web-App |
| Laufzeit des Admin-Tokens (12 h) | Nach erster Nutzung bewerten |
| `authenticateApiKeyValue` filtert nicht nach Schlüsselart (`kind`), MCP- und Geräteschlüssel passieren jede nur scope-geprüfte Route | In B0 bewusst prüfen und dokumentieren, ob v1-Routen die Art einschränken sollen |
| Upstream-Merges aus Mailflare können v1-Pfade berühren | Neue Routen in `docs/upstream-sync.md` als Tarle-eigen markieren |

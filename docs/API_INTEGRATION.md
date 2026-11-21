# API-Vertrag mit Tarle Mail

## JMAP

Der Fork implementiert JMAP unter `/jmap/*`. Discovery: `GET /jmap/session`, JMAP-Calls: `POST /jmap/api`, Autodiscovery: `/.well-known/jmap`. HTTP Authorization unterstützt Bearer-Keys und Basic mit App-Passwort.

Das JMAP-Session-Objekt liefert `primaryAccounts["urn:ietf:params:jmap:mail"]`, `apiUrl`, `uploadUrl` und `downloadUrl`.

Für Mail: `Mailbox/get`, `Email/query`, `Email/get`, `Email/changes`, `Email/set`, `Identity/get`, `EmailSubmission/set`.

Tarle Mail bildet physische Postfächer zu JMAP-Mailslots ab. Systemordner haben IDs der Form `<mailbox-id>~inbox`, `<mailbox-id>~drafts` etc. Absenderidentitäten nutzen `<mailbox-id>~<email>`. Details: `src/lib/jmap/ids.ts`.

Der Versand muss erst einen Draft mit `Email/set` erzeugen und dann `EmailSubmission/set` mit der Entwurfs-ID und der Identity-ID ausführen. Bei unbekanntem Timeout nicht blind erneut senden.

## Native Authentifizierung

M0 verwendet ein manuell angelegtes JMAP-App-Passwort (Einstellungen > Konto > App-Passwörter), gespeichert im Keychain.

Der Fork besitzt optional `POST /api/auth/device`: Login mit Passwort und Gerätname, bei MFA Challenge + Code. Der Endpunkt gibt `key`, `keyId` und `sessionUrl` zurück. `DELETE /api/auth/device` widerruft Device-Keys. Diese Strecke erst vollständig mit MFA implementieren und testen, bevor ein UI dafür angeboten wird.

## Cloudflare Access

Die Web-App kann Cloudflare Access verwenden. `/jmap/*` und `/api/auth/device` stehen laut `docs/access.md` und `src/lib/security/access-bypass.ts` für API-Clients außerhalb des Browser-Logins bereit, bleiben jedoch API-key-authentifiziert. Nie die Access-Bypass-Liste ohne Sicherheitsprüfung erweitern.

## Erweiterungen

Kalenderzugriff über `/api/calendar/events` benötigt `calendar:read` oder `calendar:write`, Einladungen zusätzlich einen passenden `send`-Scope. Die übrigen Server-APIs haben ebenfalls separate Berechtigungen; der JMAP-App-Key ist dafür nicht automatisch ausreichend.

Quellen: https://github.com/Jure-Tarle/tarle-mail/blob/main/docs/api.md und https://github.com/Jure-Tarle/tarle-mail/blob/main/docs/access.md
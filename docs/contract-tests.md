# Vertragstests gegen eine lokale Tarle-Mail-Instanz

Die Vertragstests (`Contract*` in `TMAuthTests` und `TMJMAPTests`) prüfen die Apps-Clients gegen einen echten Tarle-Mail-Server mit den Testdaten aus B11 (`docs/native-test-fixtures.md` im Web-Repo). Ohne Server und ohne `TM_CONTRACT_ENV` werden sie mit Hinweis übersprungen, `swift test` bleibt also überall grün.

## Ausführen

```sh
scripts/contract-server.sh start
TM_CONTRACT_ENV=$PWD/.contract.env swift test --package-path shared/TarleMailKit --filter Contract
scripts/contract-server.sh stop
```

`start` startet im Web-Repo (`WEB_DIR`, Standard `~/VSCode/mail-tarle-native`, Branch `native-api` oder später `main`) `npm run dev` auf Port 3000. Das Skript:

1. wendet die D1-Migrationen auf einen Wegwerf-Zustand unter `.contract/state` an (`wrangler d1 migrations apply DB --local --persist-to`) und startet den Server mit `TARLE_MAIL_TEST_STATE_PATH` darauf; der eigene `.wrangler`-Zustand des Web-Repos bleibt unberührt,
2. wartet auf Port 3000 (`CONTRACT_START_TIMEOUT`, Standard 300 s; der erste Start mit kalter Vite-Abhängigkeitsprüfung dauert mehrere Minuten, danach etwa 30 s),
3. ruft `POST /api/seed?reset=1` und danach `POST /api/seed/native?reset=1` auf,
4. schreibt die Testzugangsdaten nach `.contract.env`.

Weitere Befehle: `seed` (Daten bei laufendem Server zurücksetzen), `status`, `stop`. `start` ist wiederholbar und liefert dieselbe `.contract.env`. `stop` beendet nur die Prozessgruppe, die das Skript selbst gestartet hat (`.contract/server.pid`). Log: `.contract/server.log`.

Der Server braucht keine Geheimnisse: lokal laufen D1, R2 und Queues in Miniflare, es werden keine Cloudflare-Zugangsdaten und keine `.dev.vars` benötigt. Alles unter `.contract/` und `.contract.env` ist nicht eingecheckt und enthält nur die dokumentierten Testwerte (`native-test-password`, TOTP-Secret `NATIVETESTSECRETNATIVETESTSECRET`).

## Was geprüft wird

| Bereich | Fälle |
| --- | --- |
| `TMAuth` | Discovery von `http://localhost:3000`; Geräteanmeldung mit Scopes (Schlüssel mit `mail:extras`, `settings`, `contacts`); ohne Scopes nur `jmap`; MFA-Konto mit im Test berechnetem TOTP (RFC 6238, SHA-1) und falschem Code; falsches Passwort; deaktiviertes Konto; Passkey-Konto; `GET /api/v1/me` mit vier geteilten Postfächern in vier Rechtestufen; delegierter Admin; Abmelden widerruft den Schlüssel (danach 401) |
| `TMJMAP` | Session und Limits; `Mailbox/get` (Rollen, Ordner, geteilte Postfächer samt Rechten); `Email/query` mit Gesamtzahl und Paging über die Limits; `Email/get` (Zusammenfassung, Detail); `Identity/get`; `Identity/changes` und `Email/queryChanges` als `cannotCalculateChanges`; kleiner Blob hoch- und wieder herunterladen; EventSource liefert den aktuellen Zustand (Grenze 40 s) |

Die Geräteanmeldung erlaubt 10 Versuche pro Minute. Ein vollständiger Lauf braucht etwas mehr; die Tests warten dann einmal die geforderte Zeit (bis zu 60 s) ab und wiederholen den Aufruf.

## Bekannte Abweichungen des Servers

Zwei Fälle sind mit `withKnownIssue` festgehalten. Sie schlagen nicht fehl, melden aber, sobald der Server sich ändert und die Erwartung des Plans erfüllt wird (dann den Test anpassen):

- `POST /api/auth/device` antwortet für ein reines Passkey-Konto mit 401 „Invalid credentials“, nicht mit 403 und Hinweis auf das App-Passwort (`AuthError.passkeyOnly`, plans/01 M2.1). Den 403-Zweig gibt es nur für Konten mit Zweitfaktor-Pflicht ohne TOTP.
- `Email/query` und `Mailbox/get` auf dem Konto-Postfach (`nfx-mbx-user`) zählen 503 statt der 500 erzeugten Nachrichten, weil die zwei Vorlagen und die geplante Sendung mitgezählt werden.

## Voraussetzungen im Web-Repo

`npm run dev` (Vite mit Cloudflare-Plugin, Miniflare) und die Seed-Route `src/lib/seed-native.ts` passen derzeit nicht zusammen:

- Mehrzeilige `insert`s sind für D1 zu breit (Grenze 100 gebundene Variablen je Statement): `mailboxes` (11 Zeilen mit je 13 Variablen) und die `messages`-Pakete zu je 20 Zeilen scheitern mit „too many SQL variables“; `driveItems` und `messageAttachments` sind ähnlich breit und wurden nicht einzeln geprüft. Das Node-Runtime-Testumfeld (better-sqlite3) kennt die Grenze nicht.
- `ensureBigFile` legt die 65-MiB-Datei als Stream ohne bekannte Länge an; Miniflare-R2 verlangt einen `FixedLengthStream` („Provided readable stream must have a known length“). Die Dokumentation nennt dafür den Node-Dev-Bucket.

Bis das im Web-Repo behoben ist, lässt sich `/api/seed/native` unter `npm run dev` nicht ausführen; die Vertragstests wurden gegen eine Kopie mit kleineren Insert-Paketen und ohne die große Datei (`WEB_DIR=<Kopie>`) geprüft.

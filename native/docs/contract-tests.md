# Vertragstests gegen eine lokale Tarle-Mail-Instanz

Die Vertragstests (`Contract*` in `TMAuthTests`, `TMJMAPTests`, `TMServerAPITests` und `TMSyncTests`) prüfen die Apps-Clients gegen einen echten Tarle-Mail-Server mit den Testdaten aus B11 (`docs/native-test-fixtures.md` im Web-Repo). Ohne Server und ohne `TM_CONTRACT_ENV` werden sie mit Hinweis übersprungen, `swift test` bleibt also überall grün.

## Ausführen

Alles in einem Schritt (startet den Server, falls keiner läuft, seedet, führt `swift test --filter Contract` aus, schreibt das Log nach `.agent/evidence/contract-live.log` und stoppt nur einen selbst gestarteten Server wieder):

```sh
scripts/test-contract.sh [Logdatei]
SWIFT_TEST_ARGS="--scratch-path .build/pkg" scripts/test-contract.sh   # zusätzliche swift-test-Argumente, z. B. offline
```

Oder einzeln:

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

`Contract.routes` (`shared/TarleMailKit/Tests/TMServerAPITests/ContractRouteTests.swift`) prüft jede Methode jeder nativen `/api/v1`-Route auf 401 (unbekannter Schlüssel), 403 (Schlüssel ohne den Scope der Route, bei Verwaltungsrouten der Schlüssel eines Admins ohne Admin-Token) und 400 (kaputter JSON-Body mit voller Berechtigung und Fixture-IDs). Der Scope jeder Route ist aus dem Servercode abgelesen. Erfolgsfälle prüfen die Suiten je Routengruppe.

| Bereich | Fälle |
| --- | --- |
| `TMAuth` | Discovery von `http://localhost:3000`; Geräteanmeldung mit Scopes (Schlüssel mit `mail:extras`, `settings`, `contacts`); ohne Scopes nur `jmap`; MFA-Konto mit im Test berechnetem TOTP (RFC 6238, SHA-1) und falschem Code; falsches Passwort; deaktiviertes Konto; Passkey-Konto; `GET /api/v1/me` mit vier geteilten Postfächern in vier Rechtestufen; delegierter Admin; Abmelden widerruft den Schlüssel (danach 401) |
| `TMJMAP` | Session und Limits; `Mailbox/get` (Rollen, Ordner, geteilte Postfächer samt Rechten); `Email/query` mit Gesamtzahl und Paging über die Limits; `Email/get` (Zusammenfassung, Detail); `Identity/get`; `Identity/changes` und `Email/queryChanges` als `cannotCalculateChanges`; kleiner Blob hoch- und wieder herunterladen; EventSource liefert den aktuellen Zustand (Grenze 40 s) |
| `TMJMAP` (schreibend) | `ContractJMAPWriteTests`: `Thread/get`, leere `*/changes` ab dem aktuellen Zustand, Schlüsselwörter setzen und löschen, Verschieben, Ordner anlegen, umbenennen und löschen, Fehler je Objekt, schreibgeschütztes geteiltes Postfach, Textsuche mit Snippets, unbekannter Schlüssel, fehlerhafte Anfrage |
| `TMServerAPI` | `Contract.me`, `Contract.settings`, `Contract.contacts`, `Contract.mailExtras` (Snooze, Follow-ups, Vorlagen, Notizen, Absenderprüfung), `Contract.drive` (Ordnerbaum, Papierkorb, Ordneraktionen, Sammelaktionen, Teilen und öffentlicher Link, Upload in einem oder zwei Teilen mit Fortsetzen, Abbrechen, Fehlerfälle), `Contract.adminUsers`, `Contract.adminDomains`, `Contract.adminSystem` (Provider, Nutzung und Abrechnungstag, KI-Nutzung, Audit-Log, Aktivität); der Admin-Zugang läuft über TOTP |
| `TMSync` | `Contract.sync`: erster Abgleich füllt den leeren Speicher (Ordnerbaum, neueste Seite, absteigende Reihenfolge), der zweite findet nichts Neues; `loadOlder` lädt das Postfach bis zur Gesamtzahl ohne Lücken und Doppelte |

Die Geräteanmeldung erlaubt 10 Versuche pro Minute. Ein vollständiger Lauf braucht etwas mehr; die Tests warten dann einmal die geforderte Zeit (bis zu 60 s) ab und wiederholen den Aufruf.

## Umgebungsdatei

`TM_CONTRACT_ENV` zeigt auf `.contract.env` (`KEY=Wert`-Zeilen, Rechte 0600), die `contract-server.sh start` und `seed` schreiben. Ohne die Variable werden alle Vertragstests übersprungen. Schlüssel:

- `TM_CONTRACT_SERVER`: Basis-URL, Standard `http://localhost:3000`.
- Konten je Präfix `TM_USER`, `TM_DELEGATED_ADMIN`, `TM_MFA`, `TM_PASSKEY`, `TM_DISABLED`, `TM_DRIVE`, `TM_NODRIVE` mit `_EMAIL`, `_PASSWORD` (nicht beim Passkey-Konto), `_MAILBOX_ID`, `_ID`.
- Primär-Admin: `TM_ADMIN_EMAIL`, `TM_ADMIN_PASSWORD`, `TM_ADMIN_ID`, `TM_ADMIN_TOTP_SECRET` (für die Admin-Sitzung von `seed` gesetzt).
- MFA-Konto: `TM_MFA_TOTP_SECRET`, `TM_MFA_RECOVERY_CODES`.
- Domains und Regeln: `TM_DOMAIN_MAIN_ID`, `TM_DOMAIN_ROUTING_ID`, `TM_ROUTING_CATCHALL_RULE_ID`.
- Extras: `TM_SNOOZED_MESSAGE_ID`, `TM_SCHEDULED_MESSAGE_ID`, `TM_TEMPLATE_IDS` (Komma-getrennt).
- Drive: `TM_DRIVE_BIG_FILE_ID`, `TM_DRIVE_PUBLIC_ITEM_ID`, `TM_DRIVE_PUBLIC_TOKEN`.
- Geteilte Postfächer je Stufe: `TM_SHARED_<STUFE>_ID` und `TM_SHARED_<STUFE>_ADDRESS` (`READ_ONLY`, `FULL_ACCESS`, …).
- Großes Postfach für Paging: `TM_BULK_MAILBOX_ID`, `TM_BULK_MESSAGE_COUNT`.

## UI-Tests gegen den Server (E2E)

`scripts/test-e2e.sh macos` und `scripts/test-e2e.sh ios '<Ziel>'` führen den Testplan `E2E` der jeweiligen App aus (`xcodebuild test -testPlan E2E`), wenn `TM_CONTRACT_SERVER` gesetzt ist, sonst überspringt das Skript mit Hinweis. Weitere Argumente nach dem Ziel gehen an `xcodebuild` (zum Beispiel `-only-testing:TarleMail-iOS-UITests/ContractSmokeUITests`), ebenso `XCODEBUILD_ARGS`. Der macOS-Lauf übernimmt den Bildschirm.

Fast alle UI-Tests der Pläne laufen gegen den eingebauten Fake-Server (`-uiTesting`) und brauchen den Server nicht. Gegen den echten Server läuft genau ein Test, nur auf iOS: `ContractSmokeUITests` (plans/02 I0.4, plans/03 E13). Er startet die App ohne `-uiTesting` (echtes Netz, echte Keychain des Simulators), trägt `TM_CONTRACT_SERVER` (loopback-http ist erlaubt) als Serveradresse ein, meldet sich mit dem Fixture-Konto `TM_USER` an, wartet auf eine geseedete Nachricht in „Alle Postfächer“, öffnet sie und meldet sich wieder ab. Das Skript liest `TM_USER_EMAIL` und `TM_USER_PASSWORD` aus der Umgebungsdatei (`TM_CONTRACT_ENV`, Standard `.contract.env`) und reicht beide zusammen mit `TM_CONTRACT_SERVER` als `TEST_RUNNER_*` an den Testlauf weiter. Fehlt eine der drei Variablen, überspringt sich der Test (`XCTSkip`). Auf macOS gibt es keinen solchen Test; der Plan `E2E` läuft dort vollständig gegen den Fake.

Ablauf: `scripts/contract-server.sh start`, dann `TM_CONTRACT_SERVER=http://localhost:3000 scripts/test-e2e.sh ios 'platform=iOS Simulator,name=iPhone 17e'`, danach `scripts/contract-server.sh stop`. Der Plan `Unit` (Standard beider Schemata) braucht keinen Server; `scripts/test-all.sh` führt weder `Unit` der Apps noch `E2E` aus (es erzeugt das Projekt, führt die Paket-Tests aus und baut beide Apps; `SWIFT_TEST_ARGS` und `XCODEBUILD_ARGS` reichen Argumente durch).

Letzter Lauf am 29.11.2026: `ContractSmokeUITests` zweimal grün gegen einen lokalen Server (iPhone 17e, iOS 27.2; 102 s und 80 s). Weil auf Port 3000 ein anderer Server lief, lief dieser Server auf Port 3100: Migrationen mit `wrangler d1 migrations apply DB --local --persist-to <Zustand>`, dann im Web-Repo `TARLE_MAIL_TEST_STATE_PATH=<Zustand> npx vp dev --port 3100 --strictPort`, dann `CONTRACT_PORT=3100 scripts/contract-server.sh seed` und `TM_CONTRACT_SERVER=http://localhost:3100 scripts/test-e2e.sh ios …`. Das Dev-Skript des Web-Repos legt Port 3000 fest, daher genügt `CONTRACT_PORT` allein für `start` nicht.

## Bekannte Abweichungen des Servers

Ein Fall ist mit `withKnownIssue` festgehalten und bewusst so entschieden (plans/05, B13):

- `POST /api/auth/device` antwortet für ein reines Passkey-Konto mit 401 „Invalid credentials“, nicht mit 403 und Passkey-Hinweis. Ein eigener Hinweis würde offenlegen, dass ein Konto existiert und nur Passkeys nutzt. Die Apps zeigen den App-Passwort-Hinweis deshalb bei jedem „Zugangsdaten falsch“.

## Voraussetzungen im Web-Repo

Seit B13 (Web-Branch `native-api`, Commit `9565d6d`) seedet `/api/seed/native` auch unter `npm run dev`: Mehrzeilen-Inserts bleiben unter der D1-Grenze von 100 gebundenen Variablen, die große Testdatei wird mit fester Länge hochgeladen, und das Konto-Postfach zählt Vorlagen und eingeplante Sendungen nicht mehr mit (Gesamtzahl im Testpostfach genau 500).

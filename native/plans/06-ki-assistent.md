# KI-Assistent in den nativen Apps (B18, S13, M10, I10)

**Status:** Bauplan, freigegeben vom Projektinhaber am 03.12.2026. Er ersetzt die Notiz „M10 optional“ in `plans/01-macos-app.md` und die zurückgestellte Zeile „KI-Agenten, MCP, Entwürfe“ in `docs/FEATURE_PARITY.md`.

**Entscheidungen des Projektinhabers (03.12.2026):**

1. **Umfang:** Chat-Assistent mit Prüfen und Senden, Diktat, automatische Antwortentwürfe und Umschreiben im Composer.
2. **Server:** neue Routen unter `/api/v1/agent/*`, Geräteschlüssel mit dem neuen Scope `agent`.
3. **Plattformen:** iOS und macOS gemeinsam.

## 1. Quelle der Produktwahrheit

Web-Repo `~/VSCode/mail-tarle-native`, Branch `native-api`. Bestandsaufnahme vom 03.12.2026:

| Funktion | Web-Oberfläche | Web-Route (nur Session) | Fachlogik |
| --- | --- | --- | --- |
| Chat mit Werkzeugen (suchen, lesen, Entwurf anlegen und ändern, verschieben, gelesen markieren, Diagramme) | `AgentPanel` | `POST /api/agent/chat` (NDJSON), `GET/DELETE /api/agent/conversations[/id]`, `POST /api/agent/actions/confirm`, `GET /api/agent/availability` | `src/lib/agent/chat.ts`, `tools.ts`, `actions.ts` |
| Prüfen und Senden eines KI-Entwurfs | Seite `agent/review/[id]`, `SendReview` | `POST /api/agent/approvals`, `GET /api/agent/approvals/[id]`, `POST …/[id]/confirm` | `src/lib/agent/approvals/utils.ts` |
| Diktat | Mikrofon im Panel | `POST /api/agent/transcribe?language=` (WAV, höchstens 8 MB) | Workers-AI-Whisper |
| Automatische Antwortentwürfe | Panel: Einstellungen und Auftragsliste | `GET/PUT /api/agent/settings`, `GET /api/agent/jobs`, `POST /api/agent/jobs/[id]/retry` | `src/lib/agent/jobs/utils.ts`, `sender-rules.ts` |
| Umschreiben im Composer | **gibt es im Web nicht** | — | neu in B18 |

**Feste Regeln aus dem Web:**

- Die KI sendet nie selbst.
- Ein KI-Entwurf geht nur über eine Freigabe hinaus. `/api/send` und JMAP `EmailSubmission` weisen ihn ab (`src/app/api/send/route.ts:43`, `src/lib/jmap/identities.ts:81`).
- Verschieben, Gelesen-Markieren und Verwerfen brauchen im Chat eine Bestätigung (`pending_approval`).

## 2. Server: B18 im Web-Repo

- **Abhängig von:** B0 (`authenticateNativeRequest`).
- **Pfade:** `src/app/api/v1/agent/**`, `src/lib/api/scopes.ts`, `src/lib/auth/device-keys.ts`, `src/lib/agent/rewrite.ts` (neu), `docs/native-api-b18.md`, `docs/api.md`, `tests/native-b18.test.mjs`.

**Scope:** `agent` kommt neu in `NATIVE_SCOPES`. Die App fordert ihn beim Gerätelogin an, und er wird wie `mail:extras` immer gewährt.

- Vorhandene Geräteschlüssel haben ihn nicht und bekommen `403`.
- Die App zeigt dann „Für den Assistenten erneut anmelden“.

**Routen:** Jede ist eine dünne Hülle um dieselbe Fachlogik wie die Web-Route.

1. Schlüssel prüfen (`agent`).
2. Postfach-Einschränkung des Schlüssels anwenden.
3. Ratenbegrenzung wie im Web anwenden.

| v1-Route | Web-Zwilling |
| --- | --- |
| `GET /api/v1/agent/availability` | `/api/agent/availability` |
| `POST /api/v1/agent/chat` | `/api/agent/chat`: gleiche NDJSON-Ereignisse, gleicher Header `X-Conversation-Id` |
| `GET /api/v1/agent/conversations?mailboxId=` | `/api/agent/conversations` |
| `GET`, `DELETE /api/v1/agent/conversations/[id]?mailboxId=` | `/api/agent/conversations/[id]` |
| `POST /api/v1/agent/actions/confirm` | `/api/agent/actions/confirm` |
| `POST /api/v1/agent/approvals` | `/api/agent/approvals` |
| `GET /api/v1/agent/approvals/[id]` | `/api/agent/approvals/[id]` |
| `POST /api/v1/agent/approvals/[id]/confirm` | `/api/agent/approvals/[id]/confirm` |
| `POST /api/v1/agent/transcribe?language=` | `/api/agent/transcribe` |
| `GET /api/v1/agent/jobs?mailboxId=` | `/api/agent/jobs` |
| `POST /api/v1/agent/jobs/[id]/retry` | `/api/agent/jobs/[id]/retry` |
| `GET`, `PUT /api/v1/agent/settings` | `/api/agent/settings` |
| `POST /api/v1/agent/rewrite` | **neu**, siehe unten |

**Umschreiben (neu):** `POST /api/v1/agent/rewrite` mit `{ mailboxId, text (1–8000), action, language? }`.

- `action` ist eines von: `improve`, `shorten`, `expand`, `formal`, `friendly`, `fix`, `translate`. `language` ist nur bei `translate` Pflicht.
- Antwort: `{ text }`.
- Modell und Anbieter sind dieselben wie beim Chat des Postfachs. Die Schreibhinweise des Postfachs (`instructions`) gehen mit.
- Der eingereichte Text gilt als Daten, nicht als Anweisung.
- Höchstens 1200 Ausgabetokens. Der Verbrauch wird in `ai_usage` mit der Quelle `rewrite` erfasst.
- Rechte: Senderecht im Postfach (wie `draft_email`), dieselbe Ratenbegrenzung wie der Chat (`chat:{user}`).
- Eine Web-Oberfläche dafür ist nicht Teil von B18.

**Akzeptanz:**

1. Ohne Schlüssel `401`.
2. Ein Schlüssel ohne `agent` erhält `403`.
3. Ein Postfach außerhalb der Schlüssel-Einschränkung erhält `403`.
4. Chat, Freigabe, Einstellungen und Aufträge verhalten sich wie die Web-Zwillinge; Test gegen In-Memory-SQLite mit einem gefälschten Modell.
5. Ein KI-Entwurf lässt sich nur über `approvals/[id]/confirm` senden.
6. `tests/access-bypass.test.mjs` kennt die neuen Pfade.

## 3. Gemeinsames Package: S13 in `TarleMailKit`

- **Pfade:** `TMServerAPI/Agent/` (Client, Modelle, NDJSON-Leser), `TMFeatures/Agent/` (Feature-Modelle), `TMAuth/DeviceLogin.swift` (Scope `agent`), Tests unter `Tests/TMServerAPITests` und `Tests/TMFeaturesTests`.

**Inhalt:**

- **`AgentAPI`** für alle B18-Routen.
- **`AgentStream`:** ein `AsyncThrowingStream` über `URLSession.bytes`, das die NDJSON-Zeilen in `AgentEvent` dekodiert. Unbekannte Ereignisse werden übersprungen.
- **`AgentChatModel`:**
  - Verlauf, laufende Antwort, Werkzeugkarten (laufend, fertig, fehlgeschlagen, wartet auf Bestätigung).
  - Bestätigen einer Aktion.
  - Warteschlange für Nachrichten, die während einer laufenden Antwort geschrieben werden.
  - Liste der Unterhaltungen.
  - Web-Pfade in Ergebnissen (`/inbox/{id}`, `/drafts/{id}`, `/agent/review/{id}`) werden auf App-Ziele abgebildet. Kalender-Freigaben öffnen die Web-App.
- **`AgentReviewModel`:**
  - Freigabe anlegen, Snapshot zeigen, unbekannte Empfänger hervorheben, bestätigen.
  - `409` (veraltet oder abgelaufen) führt zu „Entwurf erneut prüfen“.
- **`AgentSettingsModel`:** Einstellungen des Postfachs, Absenderregeln, Tageslimit und die Auftragsliste mit „Erneut versuchen“.
- **`RewriteModel`:** Aktion wählen, Vorschlag zeigen, übernehmen oder verwerfen.
- **`DictationEncoder`:** Mono-16-kHz-PCM als WAV, höchstens 3 Minuten.

**Akzeptanz:**

1. NDJSON-Leser mit Testdaten: geteilte Zeilen, leere Zeilen, unbekannte Typen, Abbruch.
2. Chat-Modell mit gefälschtem Server: Text, Werkzeug, Bestätigung, Fehler, `403` ohne Scope.
3. Prüfmodell: `409` und unbekannte Empfänger.

## 4. Apps: I10 (iOS) und M10 (macOS)

| Ablauf | iOS | macOS |
| --- | --- | --- |
| Assistent öffnen | Symbol in der Leiste von Postfachliste und Reader; Sheet mit Chat. Die geöffnete Mail geht als `currentMessageId` mit | Inspektor-Spalte rechts, umschaltbar über Toolbar und ⇧⌘A; nimmt die ausgewählte Mail mit |
| Antwort | streamt Zeile für Zeile; Werkzeugkarten zeigen, was der Assistent tut; Entwurfskarte mit „Öffnen“ und „Prüfen und senden“ | gleich |
| Bestätigung | Karte mit „Bestätigen“; nichts geschieht ohne Tippen | gleich |
| Prüfen und senden | Sheet mit Absender, Empfängern (unbekannte markiert), Betreff, Text, Anhängen und Termin; „Senden“ | Sheet |
| Diktat | Mikrofon im Eingabefeld; Aufnahme bis 3 Minuten; Text landet im Feld, nicht sofort gesendet | gleich |
| Umschreiben | Composer: Auswahl oder ganzer Text, Menü „Mit KI umschreiben“ (Verbessern, Kürzen, Ausführlicher, Förmlich, Freundlich, Korrigieren, Übersetzen); Vorschau mit „Ersetzen“ | Menü im Composer und Kontextmenü |
| Auto-Entwürfe | Einstellungen › Assistent je Postfach; Auftragsliste im Assistenten | Einstellungsfenster, Tab „Assistent“ |

**Offline:** Der Assistent und das Umschreiben brauchen das Netz. Offline sind die Bedienelemente deaktiviert und zeigen den Hinweis „Offline nicht verfügbar“. Nichts wird in die Outbox gelegt.

**Datenschutz:**

- Beim ersten Öffnen des Assistenten erscheint ein Hinweis: Mailinhalte, die der Assistent liest, gehen an den Anbieter, den der Administrator eingestellt hat. Diktat geht an Cloudflare Workers AI.
- Die Bestätigung wird je Konto gespeichert.
- Audio wird nur im Arbeitsspeicher gehalten.
- Mikrofon-Berechtigung mit `NSMicrophoneUsageDescription`, nur beim ersten Diktat.

**Akzeptanz:**

1. Unit-Tests der Modelle.
2. UI-Test iOS: Assistent öffnen, Frage stellen, Entwurf öffnen, prüfen und senden (gegen den UI-Test-Server).
3. Kein Werkzeug sendet oder verschiebt ohne Bestätigung.
4. Lokalisierung Deutsch und Englisch vollständig.

## 5. Offene Punkte

- Kalenderwerkzeuge: Die Apps haben keinen Kalender. Ihre Freigaben öffnen die Web-App.
- Bestehende Installationen brauchen eine neue Anmeldung für den Scope `agent`.
- Umschreiben im Web-Composer: nicht Teil dieses Plans.

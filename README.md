# Tarle Mail App

**Status (24.11.2026): Umsetzung läuft. Seit der Freigabe am 22.11.2026 (Gate D) entstehen beide Apps und das gemeinsame Swift-Package auf dem Branch `agent/2026-11-22-native-apps`.**

Dieses private Repository enthält die Baupläne und den Code von zwei **echten nativen Apple-Apps** für Tarle Mail: einer macOS-App und einer davon funktional abgeleiteten iOS-App. Das Xcode-Projekt wird nicht eingecheckt, sondern mit XcodeGen aus `project.yml` erzeugt (`scripts/generate-project.sh`).

## Verbindliche Reihenfolge der Referenzen

1. **Funktionen, Branding, Berechtigungen und Serververhalten:** [Tarle Mail Web](https://github.com/Jure-Tarle/tarle-mail).
2. **macOS-Interaktionskonzept:** [Mailflare macOS](https://github.com/hieunc229/mailflare-macos), angepasst an Tarle Mail.
3. **Ableitung für iPhone und iPad:** Gemeinsam definierte Funktionsverträge, aber eine eigenständig native iOS-Bedienung.
4. **Apple-Bedienkonventionen:** Apple HIG und dokumentierte Skills.

## Pläne, in Umsetzungsreihenfolge

1. [Bestandsaufnahme und gemeinsame Produktdefinition](plans/00-bestandsaufnahme-und-grundlagen.md)
2. [Bauplan macOS-App](plans/01-macos-app.md)
3. [Bauplan iOS- und iPadOS-App](plans/02-ios-app.md)
4. [Gemeinsame Architektur, Projektaufbau und Shared-Pakete](plans/03-gemeinsame-architektur.md)
5. [Qualitätssicherung und Release-Abnahme](plans/04-tests-und-release.md)
6. [Server-Erweiterungen im Web-Repo](plans/05-server-erweiterungen.md)

Umsetzungsreihenfolge:

1. Grundlagen: S0–S9 und S12a (gemeinsam), B0, B1, B11, B3, B4 (Server), S11.me (nur `GET /api/v1/me`; Admin-Token folgt mit B2), S11.extras, S11.settings.
2. macOS-Kern: M0–M4.
3. Parallel: macOS M5–M9, iOS I0–I9, Server B2, B5–B10 mit den zugehörigen S10, S11.* und S12b/S12c.
4. Abnahme: M11, I11 nach `plans/04` Q7.

**Entscheidungen vom 22.11.2026:** macOS 27 und iOS 27 als Mindestversion, nur private Verteilung, Server wird um schlüsselauthentifizierte `/api/v1`-Routen erweitert (Cloudflare Access ist aktiv), Drive und Nutzerverwaltung gehören zum Umfang, Kalender und Booking sind zurückgestellt.

## Hintergrunddokumentation

- [Feature-Matrix](docs/FEATURE_PARITY.md)
- [Architekturentscheidungen](docs/ARCHITECTURE.md)
- [Native Gestaltung und Skill-Nutzung](docs/DESIGN.md)
- [Sicherheit und Authentifizierung](docs/SECURITY.md)
- [Meilensteine](docs/ROADMAP.md)
- [Quellen und Lizenzgrenzen](docs/UPSTREAM_AND_LICENSE.md)
- [Konkrete Server-Schnittstellen](docs/API_INTEGRATION.md)
- [Referenz der Web-App](docs/reference/web/README.md) und [iOS-Gestaltungsprüfung](docs/reference/ios/README.md)
- [Sicherheitsprüfung 24.11.2026](docs/qa/security-review-2026-11-24.md)
- [Agentenanweisungen](AGENTS.md)

## Stand der Umsetzung (25.11.2026)

Gebaut und im Simulator beziehungsweise in den gehosteten Mac-Tests geprüft, jeweils auf dem Branch `agent/2026-11-22-native-apps` (nichts davon liegt auf `main`):

- **Gemeinsam (`shared/TarleMailKit`, S0–S12):** Modelle, Netzwerk, JMAP, Anmeldung, lokaler Speicher, Sync und Outbox, sicherer Mail-Renderer, Server-Clients, Feature-Modelle, Push-Bausteine, Design.
- **macOS (`apps/macOS`):** M1–M9 (Shell, Anmeldung, Lesen, Organisieren, Verfassen, Tarle-Extras und Einstellungen, Offline mit lokalen Mitteilungen, Drive, Verwaltung). Leistungsmessung in `docs/perf/macos.md`.
- **iOS und iPadOS (`apps/iOS`):** I1–I9 (Shell, Anmeldung mit Face-ID-Sperre, Lesen, Organisieren und Suche, Verfassen mit Share Extension, Extras und Einstellungen, Offline und Hintergrund, Drive, Verwaltung). Barrierefreiheits- und Lokalisierungsprüfung in `docs/qa/ios/`.
- **Server (Web-Repo, eigener Branch):** schlüsselauthentifizierte `/api/v1`-Routen B0–B9 und B11–B14 mit Testdaten; die Routen stehen in `docs/api.md` des Web-Repos.
- **Sicherheitsprüfung** des Gesamtdiffs vom 24.11.2026: drei Befunde, alle behoben, siehe `docs/qa/security-review-2026-11-24.md`.

Die Matrix je Funktion steht in [docs/FEATURE_PARITY.md](docs/FEATURE_PARITY.md). Zusammengeführt sind seit dem 24.11.2026 der Konversationsmodus und Thread-Leser auf macOS, „Original anzeigen“, Konflikte bei Entwürfen, der Drive-Link beim Senden, „Anhang in Drive speichern“ (macOS und iOS), iOS-Hintergrund-Uploads, „Teilen nach Drive“, Deep Links für Verfassen und Drive und die iPad-Tastaturkürzel. In Arbeit ist der Konversationsmodus der Liste auf iOS (25.11.2026).

**Blockiert durch den Projektinhaber** (das kann kein Agent erledigen):

- Apple-Developer-Team, App Group `group.com.tarle.mail` und gemeinsame Keychain-Gruppe. Ohne sie läuft die Share Extension nicht.
- APNs-Schlüssel und die Push-Prüfung im Web-Repo (B10). Ohne beides bleiben Push und Notification Service Extension aus; die Apps nutzen lokale Mitteilungen.
- Signierung, Provisioning und Installation auf eigenen Geräten, Archiv auf einem zweiten Mac (plans/04 Q5).
- Der macOS-UI-Testlauf (braucht den Developer-Modus, `sudo DevToolsSecurity -enable`) und die manuellen Gerätetests (VoiceOver, Hintergrund-Sync, Energie- und Datenmessung, siehe `docs/perf/ios.md`).

## Zwei absolute Produktvorgaben

- **Keine Paymug-Lizenzprüfung und keine Aktivierungsstrecke zurückbringen.**
- **Kein One-Click-Upstream-Update einbauen, das Tarle Mail durch Mailflare ersetzt.**

Beide Mechanismen hat der Tarle-Mail-Fork bewusst entfernt; siehe [NOTICE.md](https://github.com/Jure-Tarle/tarle-mail/blob/main/NOTICE.md).

## Ordner

- `apps/macOS/` und `apps/iOS/`: die beiden Apps mit ihren Tests und je einem README (Stand, Bauen, Testen).
- `shared/TarleMailKit/`: das gemeinsame Swift-Package mit seinen Tests (`swift test --package-path shared/TarleMailKit`).
- `scripts/`: `generate-project.sh`, `contract-server.sh` und `test-contract.sh` (Vertragstests gegen das Web-Repo), `test-e2e.sh` (UI-Tests, Testplan `E2E`), `check-localization.sh`, `check-test-plans.sh`, `test-all.sh`.
- `plans/`: Baupläne und Anforderungen.
- `docs/`: Hintergrunddokumentation, `docs/qa/` (Prüfprotokolle), `docs/perf/` (Messungen), `docs/reference/` (Referenzen zur Web-App und zur iOS-Gestaltung).

**Stand der geprüften Quellen, 21.11.2026:** Tarle Mail Web `23a2df6100047846dd4869b7db96c5ae6100d324`, Mailflare macOS `7f9ef24012cd4af4c4bff99c08d959e85e6b227e`. Vor dem nächsten Abgleich mit dem Web-Repo erneut prüfen.
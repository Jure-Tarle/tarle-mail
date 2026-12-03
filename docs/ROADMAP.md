# Reihenfolge des Projekts

**Stand 25.11.2026.** Die Umsetzung läuft seit der Freigabe am 22.11.2026 (Gate D) auf dem Branch `agent/2026-11-22-native-apps`. Details und Arbeitspakete stehen in `plans/`, der Funktionsstand je Zeile in `docs/FEATURE_PARITY.md`.

| Stufe | Schwerpunkt | Pakete | Stand |
| --- | --- | --- | --- |
| P0 | Bestandsaufnahme | `plans/00` | erledigt |
| P1 | Baupläne | `plans/01`, `02`, `03`, `05` | erledigt (22.11.2026) |
| G | Gate D | `plans/04` | erteilt am 22.11.2026 |
| 1 | Grundlagen | S0–S9, S12a, B0, B1, B3, B4, B11 | erledigt: Package `TarleMailKit`, Server-Routen im Web-Repo |
| 2 | macOS-Kern | M0–M4 | erledigt (M0.3: Routen-Referenz und 102 Screenshots hell und dunkel in `docs/reference/web/`) |
| 3 | Ausbau parallel | M5–M9, I0–I9, B2, B5–B10, S10–S12 | erledigt bis auf Push (B10, S10-Betrieb) |
| 4 | Abnahme | M11, I11 | begonnen: Barrierefreiheit, Lokalisierung und Sicherheitsprüfung durchlaufen; Geräte- und Energiemessung, Signierung und Installation offen |
| 5 | KI-Assistent | B18, S13, M10, I10 (`plans/06`) | gebaut am 03.12.2026; macOS-Oberfläche noch nicht im laufenden Mac geprüft |
| später | Optional | Kalender, Booking | nicht begonnen |

## Was fertig ist

- **macOS:** M1–M9 (Shell, Anmeldung, Lesen, Organisieren, Verfassen, Extras und Einstellungen, Offline, Drive, Verwaltung); Leistung in `docs/perf/macos.md`.
- **iOS und iPadOS:** I1–I9; Prüfprotokolle in `docs/qa/ios/`.
- **Server (Web-Repo):** B0–B9, B11–B14; B10 nur zum Teil (Dokumentation in `docs/api.md`, Bypass-Test erweitert, Push-Versand offen).
- **Sicherheitsprüfungen:** 24.11.2026 (`docs/qa/security-review-2026-11-24.md`, drei Befunde) und 25.11.2026 über die Reparaturen (`docs/qa/security-review-2026-11-25.md`, sieben Befunde); alle behoben.

## Zuletzt zusammengeführt

Seit dem 24.11.2026 zusammengeführt und in der Matrix nachgezogen: Konversationsmodus der Liste auf iOS (29.11.2026), Smoke-Test gegen den lokalen Server (29.11.2026), Konversationsmodus, Thread-Leser, „Original anzeigen“, Konflikte bei Entwürfen und Drive-Link beim Senden (macOS), „Anhang in Drive speichern“ (macOS und iOS), iOS-Hintergrund-Uploads, „Teilen nach Drive“ (Share Extension), Deep Links für Verfassen und Drive, iPad-Tastaturkürzel.

## Blockiert durch den Projektinhaber

| Was | Blockiert |
| --- | --- |
| Developer-Team, App Group, Keychain-Gruppe | Share Extension, Notification Service Extension und Push auf dem Gerät, Installation (I0.2, M0.1) |
| APNs-Schlüssel in der Instanz, Prüfung mit einem Testgerät (B10) | Push mit entschlüsselter Vorschau, `deliverable: true` |
| Signierung, Provisioning, zweiter Mac | Installation auf eigenen Geräten, Archiv mit Hardened Runtime (plans/04 Q5, Q7) |
| macOS-UI-Testlauf (Developer-Modus, `sudo DevToolsSecurity -enable`) | Abnahme der macOS-UI-Tests |
| Geräte für VoiceOver, Hintergrund-Sync, Energie- und Datenmessung | `docs/qa/ios/` (Rest), `docs/perf/ios.md` |

Ein Meilenstein gilt erst mit Belegen als erledigt (plans/04 Q7). Offen sind deshalb M11 und I11, bis die Geräteprüfungen vorliegen.

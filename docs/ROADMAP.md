# Roadmap

## M0: Technische Basis

- [x] Monorepo mit XcodeGen und zwei nativen SwiftUI-Targets
- [x] Separat testbarer Swift-JMAP-Adapter, Keychain und App-Shell
- [x] Dokumentierte Herkunft, Lizenzfragen, API-Verträge und Produktregeln
- [ ] Xcode-Builds und UI-Tests auf Mac und iPhone
- [ ] Test mit laufender Tarle-Mail-Instanz inklusive sicherem Mailversand

## M1: Native Mail für den Alltag

- [ ] Offline-Datenhaltung, JMAP changes und verlässliche Fehler-/Retry-Semantik
- [ ] Sichere HTML-Ansicht, Anhänge, Antworten, Forward, Cc/Bcc
- [ ] Multi-Account, Suche, Filter, lokale Notifications und APNs
- [ ] SwiftUI-Politur auf beiden Plattformen mit Apple HIG-Review

## M2: Besonderheiten von Tarle Mail

- [ ] Kalender inklusive Einladungen und Wiederholungen
- [ ] Drive und Freigaben, Booking und öffentliche Termine
- [ ] Snooze, Scheduled Send, Undo Send, Follow-ups, Vorlagen
- [ ] Erweiterte Filter, Provider-Informationen, BIMI
- [ ] MCP und KI-Assistent, niemals ohne Freigabe eigenständig senden

## Abschlusskriterien

Jede Funktion hat dokumentierten Backend-Vertrag, Scopes, Testfälle, sichere Fehlerbehandlung und macOS-/iOS-Abnahme. Kein Lizenzserver, kein automatischer Upstream-Ersatz.
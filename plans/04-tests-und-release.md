# Q. Qualitäts- und späterer Releaseplan

## Ziel

Vor jeder Implementierung messbare Abnahmekriterien definieren. Dieser Plan ist bewusst unabhängig von Swift-Code und CI.

## Q0. Anforderungen prüfbar machen

Jeder Screen erhält eine Checkliste mit Funktion, Quelle im Web-Fork, API, Rolle, Normalfall, Leerzustand, Fehlerfall, Offlinefall, macOS-Verhalten, iOS-Verhalten und Barrierefreiheit. Jeder bekannte Unterschied zwischen den Plattformen wird begründet.

## Q1. Vertragsprüfung gegen den Server

1. JMAP Session, Account-ID und Mailboxrollen.
2. Geteilte Mailboxen mit nur Lesen, mit Schreiben und mit Versandberechtigung.
3. Senden über korrekt autorisierte Identität und Draft-Submission.
4. Konflikte bei Email/changes und nicht unterstützten optionalen JMAP-Aufrufen.
5. Native Scopes und Admin-Token aus `plans/05` (`mail:extras`, `settings`, `contacts`, `drive`, `admin:*`), inklusive 401/403, abgelaufenem Admin-Token und App-Passwort-Konto ohne Extras. Kalender und Booking sind zurückgestellt.
6. MFA-Challenge, Device-Key-Widerruf und Cloudflare-Access-Bypass.
7. Anhänge, Größe und nach Provider variierende Versandbegrenzungen.

## Q2. End-to-End-Abnahme unter macOS

Szenarien: Von Login bis Inbox, Eingang einer Testmail, lesen, antworten, weiterleiten, Anhänge, mehrere Accounts, geteilte Mailbox, Offline-Verhalten, Suche, Tastaturkürzel, Fenstergrößen, VoiceOver und Dark Mode. Tarle-spezifische Module einzeln prüfen.

## Q3. End-to-End-Abnahme unter iOS und iPadOS

Szenarien: iPhone-Erststart, MFA, Inbox, Push-Deep-Link, Compose per Touch, Share Sheet und Files Picker, Mobilfunk-Wechsel, App-Suspend, Draft-Wiederaufnahme, iPad-Multicolumn, Dynamic Type, VoiceOver, Reduzierte Bewegung.

## Q4. Sicherheit, Performance und Daten

1. Keine Klartextgeheimnisse oder personenbezogene Inhalte in Logs.
2. Keine externe Bildnachladung ohne ausdrückliche Freigabe.
3. Unbekannte Sendeantwort führt nicht zu blindem Wiederholversand.
4. Berechtigungsprüfung für jede Mutation; Admin-Aktionen ausdrücklich gesondert.
5. Cachelöschung nach Abmeldung, kontrollierte Speicherung und sichere Backups.
6. Lange Mailboxen, HTML-Inhalte, große Anhänge, ungewöhnliche Namen, Zeitzonen und schlechte Netzwerke.

## Q5. Packaging und private Nutzung

**Mac:** Signing, Hardened Runtime, Test auf eigener Hardware, Updateverfahren ohne destruktive Upstream-Übernahme.

**iPhone/iPad:** Signing mit Apple Developer Team, Provisioning Profile, Installation aus Xcode oder Ad hoc, Push-Entitlements, Tokenrotation, Datenschutzberechtigungen. Keine App-Store-Veröffentlichung vorausgesetzt.

## Q6. Offline-Testkatalog (beide Plattformen)

| # | Szenario | Erwartung |
| --- | --- | --- |
| O1 | App startet ohne Netz | Cache wird angezeigt, Zustand „Offline“, keine Fehlermeldung pro Ordner |
| O2 | Markieren, Verschieben, Löschen offline | Sofort sichtbar, Outbox zählt hoch, nach Reconnect übertragen, Outbox leer |
| O3 | Offline-Aktion wird vom Server abgelehnt (z. B. Recht entzogen) | Sichtbarer Rollback mit Hinweis, Outbox-Eintrag als fehlgeschlagen |
| O4 | Entwurf offline schreiben, App beenden, online starten | Entwurf vorhanden, danach auf dem Server |
| O5 | Senden offline | Mail bleibt in der Outbox, wird nach Reconnect genau einmal gesendet |
| O6 | Netzabbruch nach Submission, vor der Antwort | Idempotenzprüfung findet die gesendete Mail, kein zweiter Versand |
| O7 | Gleiche Mail auf zwei Geräten gleichzeitig verschoben | Server-Endzustand gewinnt, beide Geräte zeigen ihn nach dem nächsten Sync |
| O8 | Server meldet `cannotCalculateChanges` | Kontrollierter Resync ohne Datenverlust in der Outbox |
| O9 | Schlüssel während Offline-Phase im Web widerrufen | Nach Reconnect Zustand „Erneut anmelden“, Outbox bleibt bis zur Entscheidung erhalten |
| O10 | Speichergrenze erreicht | Älteste Mails außerhalb der Grenze werden aus dem Cache entfernt, Serverdaten unberührt |
| O11 | Drive-Upload, Netz weg, App neu gestartet | Upload setzt beim nächsten fehlenden Teil fort |

## Q7. Release-Checklisten

**Gemeinsam:** Q1–Q4 und Q6 grün mit Belegen; `security-review` über den Gesamtdiff ohne offene Befunde; Suche nach `paymug`, `license`, `activation`, `updater` im App-Code ohne Treffer; Feature-Matrix vollständig gepflegt; keine Geheimnisse im Repo (`git grep` auf `ep_`, `BEGIN PRIVATE KEY`).

**macOS:** M0–M9 und M11 abgeschlossen; E2E-Testplan grün; VoiceOver- und Tastaturprotokoll in `docs/qa/macos/`; Leistungsmessung in `docs/perf/macos.md`; signiertes Archiv mit Hardened Runtime und Sandbox startet auf einem zweiten eigenen Mac; Push oder lokaler Fallback manuell geprüft.

**iOS/iPadOS:** I0–I9 und I11 abgeschlossen; E2E-Testplan grün auf iPhone- und iPad-Simulator; Gerätematrix-, VoiceOver- und Dynamic-Type-Protokoll in `docs/qa/ios/`; Energie- und Datenmessung in `docs/perf/ios.md`; Installation auf eigenem iPhone, Push mit entschlüsselter Vorschau, Deep Link und Hintergrund-Sync manuell geprüft.

## Freigabe-Gates

**Gate A:** Tarle-Mail-Funktionen und beide Screenflows dokumentiert.

**Gate B:** Sicherheit, Auth und API-Scopes vollständig spezifiziert.

**Gate C:** Gemeinsame Architektur und Plattformunterschiede abgenommen.

**Gate D:** Erst nach gesondertem Auftrag dürfen Swift-Code, Xcode-Projekt, Tests oder CI erstellt werden.

Die aktuell vorliegenden Planungsdokumente bedeuten nicht, dass Gate D bereits freigegeben wäre.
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
5. Tarle-Mail-REST-Scopes für Kalender, Booking, Drive und Admin, inklusive 401/403.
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

## Freigabe-Gates

**Gate A:** Tarle-Mail-Funktionen und beide Screenflows dokumentiert.

**Gate B:** Sicherheit, Auth und API-Scopes vollständig spezifiziert.

**Gate C:** Gemeinsame Architektur und Plattformunterschiede abgenommen.

**Gate D:** Erst nach gesondertem Auftrag dürfen Swift-Code, Xcode-Projekt, Tests oder CI erstellt werden.

Die aktuell vorliegenden Planungsdokumente bedeuten nicht, dass Gate D bereits freigegeben wäre.
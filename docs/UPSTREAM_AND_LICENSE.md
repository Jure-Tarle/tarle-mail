# Herkunft, Lizenzen und Grenzen des Plans

## Tarle Mail Web

https://github.com/Jure-Tarle/tarle-mail

Laut `NOTICE.md` ist Tarle Mail ein modifizierter Mailflare-Fork unter AGPL-3.0, mit Teilen aus OpenInbox unter MIT-Lizenz. Der Fork dokumentiert die Entfernung von Paymug-Lizenzkontrolle/Aktivierung und die Deaktivierung des Updates, das den Fork durch den Upstream-Stand ersetzt.

Diese Entfernung ist Bestandteil der Produktanforderungen der nativen Tarle-Mail-Apps. Sie ist **keine** Erlaubnis, weitere Rechte- oder Serverprüfungen anderer Produkte zu umgehen. Lizenz- und Attributionpflichten des tatsächlich verwendeten Quellcodes sind unabhängig davon zu beachten.

## Mailflare für macOS

https://github.com/hieunc229/mailflare-macos

Die Desktop-App steht nach ihrem Repository unter AGPL-3.0. Sie dient als **Bedien- und Architekturreferenz**. Der Plan sieht keine ungeprüfte Codeübernahme vor. Besonders sind Paymug-/Lizenzmanager und Upstream-Updater nicht in die eigene App zu integrieren.

## Mailflare Core

https://github.com/hieunc229/mailflare-core

Der Rust-Core enthält JMAP, Synchronisation und Swift-Bindings. Beim aktuellen Review wurde keine eindeutige LICENSE-Datei im Root gefunden. Vor direkter Codeübernahme Berechtigung, Lizenz und Kompatibilität zum Tarle-Mail-Fork klären. Der Plan ist unabhängig davon ausführbar, ob dieser Core später verwendet wird.

## Umfang dieses Repositories

Dieses Repository enthält nur eigene **Planungsdokumente** und leere Strukturordner. Es enthält keine übernommene Mailflare-Implementierung, kein Rust-Core, keine Swift-App und derzeit keine installierbare Anwendung.

Bei späterer Verteilung einer vom AGPL-Upstream abgeleiteten Anwendung die Pflichten für Quellcode, Kennzeichnung und Lizenztexte gesondert prüfen.
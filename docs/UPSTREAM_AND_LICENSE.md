# Herkunft und Lizenzprüfung

## Tarle Mail

https://github.com/Jure-Tarle/tarle-mail

Das `NOTICE.md` des Forks nennt Mailflare unter AGPL-3.0, sowie aus OpenInbox (MIT) adaptierte Komponenten. Der Fork enthält Branding und zusätzliche Funktionalitäten, entfernt die Paymug-Lizenzprüfung und deaktiviert das One-Click-Update, das den Fork durch den Upstream-Baum ersetzt. Beide Produktentscheidungen sind bindend.

## Mailflare macOS

https://github.com/hieunc229/mailflare-macos

Die Mac-App steht unter AGPL-3.0. Sie ist Designreferenz. Quellcode nicht ohne Lizenzprüfung kopieren. Insbesondere `Mailflare/Store/LicenseManager.swift` und `Mailflare/Store/AppUpdater.swift` nicht übertragen.

## mailflare-core

https://github.com/hieunc229/mailflare-core

Rust-Core mit iOS-Builder und UniFFI/Swift-Bindings. Bei Prüfung enthielt der Root keine LICENSE-Datei. Vor direkter Übernahme sind die Nutzungsrechte mit dem Urheber zu klären. Daher nutzt die erste native Basis eine eigenständige Swift-JMAP-Implementierung.

## Veröffentlichung

Der neu erstellte Startcode erhält zunächst keine öffentliche Distributionslizenz. Das Repository kann privat bleiben. Sollte später Upstream-AGPL-Code übernommen werden, müssen die Lizenzpflichten des Gesamtergebnisses separat geklärt werden.
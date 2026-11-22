# Projektregeln: Tarle Mail native Apps

## Derzeit ausschließlich Planung

**Keinen Swift-Code, keine Views, kein Swift-Paket, keine Xcode-Datei, keine Tests und keine CI zum Kompilieren erzeugen, solange der Auftrag nur Planung umfasst.** Zulässig sind Strukturplatzhalter, Analyse, Roadmap, Screenpläne, Schnittstelleninventar, Entscheidungsunterlagen und Abnahmekriterien.

## Quellen und Priorität

- Tarle Mail Web `Jure-Tarle/tarle-mail` ist die Quelle der Produktwahrheit.
- Mailflare macOS `hieunc229/mailflare-macos` ist ein konkretes Desktop-Referenzprodukt, nicht die Quelle der Tarle-Mail-Feature-Liste.
- Die iOS-App wird nach dem macOS-Funktionsmodell geplant, aber nicht pixelgenau vom Mac kopiert.
- JMAP, Auth und zusätzliche REST-APIs ausschließlich nach der tatsächlich vorliegenden Implementierung dokumentieren.
- Änderungen aus Tarle-Mail-Web sind immer auf die Funktionsmatrix beider Apps abzugleichen.
- **Verboten:** Paymug-Lizenzcheck, Paymug-Aktivierung, Upstream-One-Click-Update zum Ersetzen des eigenen Forks.

## Vorgeschriebene Skills für spätere Umsetzung und Designreviews

- **SwiftUI Expert Skill:** https://github.com/AvdLee/SwiftUI-Agent-Skill, Skill `swiftui-expert-skill`. Für Architektur von Views, State, Listen, Navigation, Performance und Plattformunterschiede.
- **Apple HIG Skill:** https://github.com/davidcafor/apple-hig-skill, Skill `apple-hig-skill`. Für Plattformkonventionen, Accessibility, Struktur und native UI.
- **Apple Design:** https://github.com/emilkowalski/skills/tree/main/skills/apple-design, Skill `apple-design`. Ergänzend für Feedback, Gesten, Animationen und Bewegung; Beispiele aus Web-CSS nicht in SwiftUI kopieren.

Skills sind **vorgesehen und dokumentiert**, nicht automatisch als Abhängigkeiten installiert oder ausgeführt. Offizielle Apple Human Interface Guidelines haben Vorrang.

## Freigabecheck vor dem Codieren

Für jedes Feature erst Quelle und Serverroute, benötigte Berechtigung, macOS-Bedienfluss, iOS-Bedienfluss, Offlineverhalten, Datenschutz, Testfälle und Abnahmekriterien vervollständigen. Unbestätigte Punkte als offen kennzeichnen. Kein Code in dieser Planungsphase.
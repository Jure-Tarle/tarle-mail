# Native Gestaltung und Herkunft

## Priorität

1. Das Produkt Tarle Mail definiert Inhalte, Feature-Namen, Markenidentität und Nutzerabläufe.
2. Mailflare macOS dient als **Desktop-Interaktionsreferenz**, nicht als Vorlage für das ungeprüfte Kopieren des Codes.
3. Apple HIG definiert die korrekten Muster für iOS, iPadOS und macOS.

Der aktuelle Tarle-Mail-Web-Fork nutzt unter anderem `#f6f8fc` als hellen Hintergrund und `#0b57d0` als Akzent. Diese Werte sind **Referenz**, nicht die Anweisung, alle Apple-Systemfarben zu ersetzen. Semantische Systemfarben, Kontrast und Dark Mode haben Vorrang.

## Geplanter Mac-Aufbau

Mehrspaltige Sidebar mit Accounts und Bereichen, Liste mit Conversations, großes Lesefenster, Suche in der Toolbar, native Menüleiste, Tastaturkürzel und frei anpassbare Fenster. Kalender, Drive, Booking und KI als klar unterscheidbare Funktionsbereiche. Mailflare macOS liefert bewährte Konzepte, während Tarle Mail zusätzliche Bereiche und Berechtigungen definiert.

## Geplanter iPhone-Aufbau

Navigationshierarchie für kleine Displays: Funktionsbereich, Postfächer, Nachrichtenliste, Lesedetail. Composer als systemkonformes Sheet. Optional eine native Tab-Navigation für Mail, Kalender, Drive und weitere Funktionen erst nach Screenflow-Entscheidung. Große Displays können mehrspaltig werden.

## Skills für künftige Review- und Implementierungsphasen

- **SwiftUI Expert Skill:** https://github.com/AvdLee/SwiftUI-Agent-Skill
- **Apple HIG Skill:** https://github.com/davidcafor/apple-hig-skill
- **Apple Design:** https://github.com/emilkowalski/skills/tree/main/skills/apple-design

Sie sollen bei der späteren Umsetzung aktiv benutzt werden. Apple Design enthält teilweise Web-spezifische Hinweise, daher nur auf native Konzepte übertragen, nicht den Web-Code.

## Abnahme

Jeder Screen muss Zustände für Laden, Leer, Fehler und Berechtigung besitzen, mit VoiceOver, Dynamic Type, Tastatur auf Mac, Reduced Motion, Dark Mode und iPhone-Einhandbedienung bewertet werden. Die visuellen Referenzen ersetzen keine Geräteprüfung.
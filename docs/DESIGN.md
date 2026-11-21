# Design und Apple HIG

## Quelle und Identität

Tarle Mail Web ist die funktionale und Markenreferenz. Die Web-App nutzt helles Grau `#f6f8fc`, Text `#202124`, Akzent `#0b57d0`, weiße Karten und Dark Mode. Die bestehenden Brand-Assets dürfen nach Prüfung der Nutzungsrechte als App-Icons angepasst werden.

Mailflare macOS ist die Desktop-Referenz für Sidebar, Nachrichtenliste, Lesefenster, Toolbar, Suche, Composer und Tastatur. Es soll sich trotzdem wie **Tarle Mail** anfühlen.

## macOS

Native mehrspaltige `NavigationSplitView`, frei skalierbare Fenster, eine Sidebar für Konten und Ordner, Tastaturkommandos und systemkonforme Menüs. Kein Browser-Look, keine künstlich nachgebaute iPhone-Tabbar.

## iOS und iPadOS

Kompakte Navigation auf dem iPhone; auf größeren Geräten mehrspaltig. Native Sheets für Compose, Listen und Systemaktionselemente. Safe Areas, VoiceOver, Dynamic Type, Reduced Motion und Hell/Dunkel ab erster Version.

## Regelwerk für Agenten

1. SwiftUI Expert Skill für Dataflow, Listen, Navigation, Apple-API-Verfügbarkeit und Performance.
2. Apple Design Skill für unmittelbares Feedback, unterbrechbare Bewegung und klare räumliche Beziehung. Web-CSS nicht in den nativen Client übernehmen.
3. Apple HIG Skill für plattformspezifische Interaktionskonventionen. Offizielle Apple HIG hat Vorrang.

Kein dekorativer Effekt darf Lesbarkeit oder Steuerbarkeit beeinträchtigen. Für E-Mails zuerst Plaintext; HTML später nur mit Sanitization und standardmäßig blockierten Remote-Images.
# M. Detaillierter Plan für Tarle Mail auf macOS

## Zielbild

Eine echte, vollständig native macOS-Anwendung in Swift und SwiftUI. Das Bedienkonzept orientiert sich an der bestehenden Mailflare-Mac-App, die Produktfunktionen und das Design an **Tarle Mail Web**. Nicht bloß ein Browserfenster, keine unveränderte Mailflare-App mit neuem Logo.

Die Web-App bleibt funktionale Quelle der Wahrheit. Ziel ist zunächst eine belastbare Mail-App. Anschließend wird der vollständige Tarle-Mail-Funktionsumfang modular ergänzt.

## Referenzkarte: Woher welches Verhalten kommt

| Aspekt | Maßgebliche Quelle | Mac-Konsequenz |
| --- | --- | --- |
| Produktname, Farben, Branding, Datenrechte | Tarle Mail Web | Eigenständiges Tarle-Mail-Erlebnis |
| Sidebar, Leselayout, Composer, Tastatur | Mailflare macOS | Bekannte produktive Desktop-Muster |
| JMAP, Identitäten, Mailboxen | Tarle-Mail-Server | Serverkompatibilität statt blindem Portieren |
| Kalender, Booking, Drive, AI, Admin | Tarle Mail Web | Neue Funktionsbereiche zusätzlich zum reinen Mailclient |
| Systemmenüs, Drag & Drop, Fenster | Apple HIG und SwiftUI Expert | Vollständig native Interaktion |

## M0. Desktop-Anforderungen präzisieren

**Ziel:** Auf Grundlage der Quellrecherche einen verbindlichen Mac-Produktvertrag erstellen.

**Arbeiten:**
1. Screenshot- und Flow-Inventar der aktuellen Tarle-Weboberfläche erstellen.
2. Mailflare macOS auf konkrete Desktoppatterns prüfen: `SidebarView`, `MessageListView`, `ReaderView`, `ComposeView`, `SettingsView`, `AIChatPanel`.
3. Mapping von jedem Tarle-Web-Modul auf einen Mac-Navigationspunkt erstellen.
4. Identitäten, shared mailboxes und Rollen vorab auf UI-Grenzen überprüfen.
5. Alle Funktionen priorisieren und abhängige Serverrouten zuordnen.
6. Änderungen am Web-Fork seit dem Quellen-Stichtag dokumentieren.

**Ergebnis:** Freigegebenes Navigationsdiagramm, Screenliste, Feature-Matrix und offene API-Fragen.

**Abnahme:** Jeder zentrale Web-Workflow ist im Mac-Screeninventar enthalten, keine alte Mailflare-Lizenz- oder Updatefunktion übernommen.

## M1. Native Mac-Informationsarchitektur und Design

**Ziel:** Die Grundform des Programms festlegen, ohne sie bereits zu programmieren.

**Geplante Hauptbereiche:** Mail, Kalender, Booking, Drive, Kontakte, Assistent, Einstellungen und je nach Rolle Administration.

**Mail-Fenster:** Links eine dauerhaft sichtbare oder einklappbare Account- und Ordner-Sidebar, mittig die Nachrichten- oder Threadliste, rechts der Lesebereich. Die Toolbar enthält Compose, Suche, Refresh und kontextuelle Aktionen. Mehrere Fenster, Fenstergrößen, native Menüleiste und Command-Tastaturkürzel gesondert beschreiben.

**Detailentscheidungen:**
1. Welche Bereiche primär in die Sidebar gehören, welche in einen eigenen Arbeitsbereich.
2. Ob ein Thread als eine Zeile dargestellt wird und wie ungelesene Nachrichten gruppiert sind.
3. Was bei schmalem Fenster kollabiert: Sidebar zuerst, danach die Nachrichtenliste.
4. Ein konsistentes, plattformtypisches Layout für Modals, Inspektoren, Popovers, Menüs und Preferences.
5. Wie Tarle-Mail-Farben und Markenelemente mit systemeigenem Dark Mode und barrierefreien Kontrasten kombiniert werden.
6. Designsystem für Loading, Empty, Error, Offline, Berechtigungsfehler und gesperrte Aktionen.

**Ergebnis:** Mac-Wireframes und Screen-Spezifikationen für Hauptfenster, Compose, Suche, Account Setup, Kalender, Drive und Settings.

**Abnahme:** Apple HIG Review, Tastatur- und VoiceOver-Pfade beschrieben, kein WebView-Layout als Primärkonzept.

## M2. Anmeldung, Konten und Rechte

**Ziel:** Authentifizierung und Berechtigungsanzeige für Mac festlegen.

**Geplante Schritte:**
1. Serveradresse eingeben und JMAP-Session validieren.
2. Primärweg definieren: Tarle-Geräteanmeldung mit sauberer MFA-Unterstützung oder explizites JMAP-App-Passwort.
3. App-Passwort/Device-Key ausschließlich im Keychain.
4. Kontoauswahl, mehrere Domains, Absenderidentitäten und geteilte Postfächer darstellen.
5. Abmelden mit serverseitigem Device-Key-Widerruf spezifizieren, wo ein solcher verwendet wird.
6. Rechte je Postfach für Lesen, Schreiben, Versenden und Administration sichtbar machen.
7. Cloudflare Access Bypass korrekt behandeln und nicht als Auth-Umgehung interpretieren.

**Abnahme:** Keine stillschweigende Nutzung eines Admin-Keys für Mail- oder Kalenderfunktionen. Keine Klartext-Credentials in Preferences.

## M3. Mail-Lesen, Navigation und Suche

**Ziel:** Den zentralen Desktop-Workflow vollständig spezifizieren.

**Screenflows:**
1. Inbox, Sent, Drafts, Archive, Spam und Trash.
2. Geteilte Postfächer, persönliche Ordner und Kontextmenüs.
3. Threadansicht mit Absendern, Anhängen, Markierungen und schnellen Aktionen.
4. Lesen von Plaintext und HTML; Remote-Images und Links bewusst absichern.
5. Suche über Absender, Empfänger, Betreff, Text und Systemfilter.
6. Mehrfachauswahl für Archivieren, Markieren, Verschieben und Löschen.
7. Leerzustände, Ladezustände, fehlende Berechtigungen, Offlinezustand.
8. Lokaler Cache und Fortsetzung unterbrochener Synchronisation.

**Wichtige Backend-Grenze:** JMAP `Email/queryChanges` meldet im Fork keine auswertbaren Query-Änderungen. Das spätere Sync-Konzept muss diesen Punkt berücksichtigen.

**Ergebnis:** Screen- und Zustandsmatrix inklusive Handlungen für einzelne und mehrere Nachrichten.

## M4. Verfassen und Versand

**Ziel:** Composer und Versandablauf aus dem echten Tarle-Mail-Verhalten ableiten.

**Zu planen:**
1. Neues Fenster oder Sheet für Compose, Antwort, Antwort an alle und Weiterleitung.
2. Senderidentität, Aliases, Cc, Bcc, Header und korrekte Thread-Verknüpfung.
3. Rich Text, Plaintext-Alternative, Signaturen, Vorlagen, Quick Replies und Anhänge.
4. Dateien und Bilder per Drag & Drop, Dateidialog, Bildvorschau, Quick Look.
5. Entwürfe automatisch sichern; Konflikte von mehreren Geräten behandeln.
6. Geplanter Versand, Undo Send, Provider-Grenzen und Fallbacks nach serverseitigem Vertrag.
7. Fehler und Unsicherheit nach Timeout ohne doppelten Versand.
8. Empfängerprüfung, Größenlimits, Freigabe externer Links und Versandstatus.

**Backend-Realität:** Tarle JMAP erstellt Entwürfe mit `Email/set`; `EmailSubmission/set` sendet einen Draft. Anhänge laufen über Blob-Upload, das Löschen aus Trash kann dauerhaft sein. Daran muss sich die Mac-UX orientieren.

**Abnahme:** Jede Compose-Aktion besitzt einen beschriebenen Zustand, Erfolg, Fehler und Wiederherstellungsweg.

## M5. Offline, Benachrichtigungen und Performance

1. Lokale Datenhaltung mit Indexierung, Speichergrenzen, Verschlüsselungs- und Löschkonzept spezifizieren.
2. Synchronisationsfenster, Pagination, JMAP `Email/changes`, EventSource und Fehlerbehandlung definieren.
3. Konflikte bei Gelesen-Status, Archivierung und Entwürfen beschreiben.
4. Outbox und Wiederaufnahme von Aktionen mit Idempotenz sicherstellen.
5. Native Benachrichtigungen, Dock Badge und Fokusverhalten festlegen.
6. Netzwechsel, Schlafmodus, Neustart, langsame Verbindungen und große Postfächer einplanen.

**Abnahme:** Ein dokumentierter Offline/Online-Zustandsautomat und Testkatalog existieren, bevor eine Implementierung beginnt.

## M6. Tarle-spezifische Mailfunktionen

Snooze, Regeln, Filter, geplante Nachrichten, Rückgängig-Senden, Follow-ups, Auto-Reply, Weiterleitung, Signaturen, Templates, BIMI-Anzeige, Senderlogos, Aliasverwaltung und Nutzung mehrerer Versandprovider.

Für jede Funktion festhalten: Web-Quelle, API-Endpunkt, Berechtigung, Mac-Eingangspunkt, Dialogfluss, Konfliktbehandlung und Offlineverhalten.

**Abnahme:** Alle geplanten Web-Funktionen sind in `docs/FEATURE_PARITY.md` erfasst; fehlende native API-Schnittstellen sind als Backend-Abhängigkeit markiert.

## M7. Kalender, Booking und Drive

**Kalender:** Monats-, Wochen-, Tages- und Agendaansicht, Terminbearbeitung, Wiederholungen, Zeitzonen, Teilnehmer, Einladungen, Kalenderberechtigungen.

**Booking:** Eigene Booking-Links, Verfügbarkeiten, Hosts, Dauer, öffentliche Seiten, Konflikte und Teilen des Links.

**Drive:** Dateien, Ordner, Upload per Drag & Drop, Download, Vorschau, Dateiaktionen, Sharing und Rechte.

**Abnahme:** Jeder Bereich erhält getrennte Screenmaps und Berechtigungsmodelle; keine ungesicherte Wiederverwendung von Web-Session-Endpunkten.

## M8. Assistent, Sicherheit und Administration

1. Optionales KI-Panel nach dem Mac-Referenzprodukt, aber mit Tarle-Mail-Agenten und MCP als funktionalem Backend.
2. Entwürfe durch KI immer vor tatsächlichem Senden bestätigen.
3. API-Schlüssel nur mit explizitem Berechtigungsumfang und sicheren Speicherregeln.
4. Optionaler Admin-Bereich: Domains, DNS-Status, Routing, Benutzer, Mailboxes, Provider, Limits, Audit und Usage.
5. Administratoraktionen konsequent von normalen Mailaktionen trennen.
6. Entfernte Paymug-Aktivierung und One-Click-Upstream-Ersetzung niemals wieder einführen.

## M9. Mac-Abnahme vor der iOS-Ableitung

**Benötigte Dokumente:** finale Mac-Screens, Navigation, Permissions, API-Matrix, Datenmodelle, Fehlerszenarien, Offline-Regeln, Tests und offene Entscheidungen.

**Fachliches Gate:** Der Mac-Funktionsvertrag ist eindeutig genug, um auf kleinere Displays übersetzt zu werden. Die iOS-App darf nicht starten, indem ungeprüft Mac-Fenster verkleinert werden.

**Implementierung:** Nicht Teil dieses Auftrags.
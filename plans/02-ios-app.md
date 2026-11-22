# I. Detaillierter Ableitungsplan für Tarle Mail auf iPhone und iPad

## Ausgangspunkt

Die mobile App wird **aus der fachlichen macOS-Spezifikation abgeleitet**, nicht aus deren Fensterlayout oder SwiftUI-Views. Grundlage bleiben die aktuellen Tarle-Mail-Webfunktionen. Apple HIG für iPhone und iPad hat Vorrang vor der Nachbildung von Desktop-Bedienung.

**Das bedeutet:** gleiches Konto, gleiche Mailboxen, gleiche serverseitige Daten, gleiche Rechte, gleiche zentrale Mailfunktionalität. Unterschiedlich sind Navigation, Composer, Gesten, Benachrichtigungen, Hintergrundbetrieb und Bildschirmorganisation.

## Vererbte und eigene Bausteine

| Gleich zwischen Mac und iOS | Eigene mobile Entscheidung |
| --- | --- |
| JMAP-Vertrag, Nachrichten und Rechte | Kompakte Navigationshierarchie |
| Identitäten und Mailboxen | Einhandbedienung, Swipe-Aktionen |
| Nachrichten- und Kalenderdaten | Listen, Karten, Tabs und Sheets |
| Versandregeln und Entwürfe | Mobiler Composer, Keyboard-Handling |
| Sicherheit und Schlüsselstrategie | Face ID/Touch ID nach Freigabe |
| Fehlerzustände und Offline-Regeln | Hintergrundverhalten und APNs |
| Tarle-Mail-Funktionsinventar | Files-App, Share Sheet, iOS-Systempicker |

## I0. Abnahme der Mac-Vorarbeit

1. Funktionsmatrix, Informationsarchitektur, Zustandsmodelle und API-Liste aus dem Mac-Plan übernehmen.
2. Für jede Mac-Funktion den wichtigsten mobilen Use Case und dessen Häufigkeit bestimmen.
3. Jede Funktion als vollständig nativ umsetzbar, angepasst umsetzbar oder vorläufig zurückgestellt klassifizieren.
4. Abhängigkeiten von Desktop-only APIs, großen Tabellen und Multiwindow-Funktionen markieren.
5. Mobile Screens nicht aus den Mac-Ansichten 1:1 kopieren.

**Ergebnis:** Mobile Funktionsmatrix und Liste der Plattformabweichungen.

## I1. Native Informationsarchitektur

**Zu entwerfende Wege:**
1. App-Start und Kontoauswahl.
2. Navigation zwischen Mail, Kalender, Booking, Drive und gegebenenfalls Assistent.
3. Innerhalb von Mail: Postfachübersicht, Nachrichtenliste, Conversation-Ansicht und Lesen.
4. Öffnen einer Nachricht aus einer Push-Benachrichtigung, einem Link oder der Suche.
5. Rücknavigation mit korrekter Beibehaltung von Filter, Scrollposition und ausgewähltem Account.

**Entscheidungsfrage:** Wird eine Tabbar für Hauptprodukte eingeführt oder eine zentrale Bereichsauswahl? Vor dem Umsetzen zwei Wireframe-Varianten vergleichen.

**iPad:** Größere Breite soll Multi-Column-Layouts ermöglichen; iPhone bleibt in der Regel einspaltig.

**Abnahme:** Jede wichtige Aktion ist mit wenigen Schritten erreichbar, auch ohne Maus und Tastatur.

## I2. Anmeldung und Konten

1. Sichere Servererkennung für eigene HTTPS-Domain.
2. Device-Login inklusive MFA oder ein JMAP-App-Passwort als explizite Alternative.
3. Keychain, optional biometrische Sperre und nachvollziehbares Session-Verhalten.
4. Mehrere Accounts, Domainwechsel und Absenderidentitäten.
5. Berechtigungen geteilter Postfächer sichtbar machen.
6. Abmelden, Schlüsselwiderruf, Cachelöschung, Neuinstallation und Gerätewechsel beschreiben.
7. Anmeldung über Cloudflare Access nicht fälschlich für JMAP voraussetzen.

**Abnahme:** Keine Secrets in Log, Notification oder ungeschützter lokaler Speicherung.

## I3. Inbox, Suche und Lesen

1. Große, gut erfassbare Nachrichtenliste mit Absender, Betreff, Vorschau, Zeit und Lesestatus.
2. Native Swipe-Aktionen für Archiv, Löschen, Gelesen/ungelesen und Snooze, abgestimmt auf Nutzerpräferenzen.
3. Conversation-Ansicht mit aufklappbaren Nachrichten und deutlichen Trennungen zwischen Antworten.
4. Safe-HTML-Darstellung und Blockade externer Bilder bis zur Freigabe.
5. Suche als eigenständiger Zustand mit Filtern und zuletzt verwendeten Suchbegriffen.
6. Geteilte Postfächer, Aliasrechte, Mehrfachauswahl und Batch-Aktionen.
7. Listen-Pagination, Pull to Refresh, Offline-Indikatoren und neue Nachrichten ohne Springen des Lesefokus.

**Abnahme:** Gesten besitzen alternative sichtbare Buttons und VoiceOver-Aktionen.

## I4. Mobile Compose-Erfahrung

1. Neue Mail als native Vollbild- oder Sheet-Interaktion.
2. An, Cc, Bcc, Absenderauswahl, Kontakte und Empfängerchips.
3. Keyboard-verträgliche Eingabe, Formatierung, Anhänge, Entwürfe und Autosave.
4. Antwort, Weiterleitung, Thread-Zitate und Vorlagen.
5. Fotos/Dateien über Photos Picker und Files Picker, Teilen aus anderen Apps über systemnahe Wege.
6. Anzeigen von Limits und Versandproblemen, Umgang mit geplanter Zustellung und Undo Send.
7. Bei instabiler Verbindung sichere Wiederaufnahme; keine doppelte Zustellung.

**Abnahme:** Entwurf bleibt nach App-Wechsel, Unterbrechung oder Abbruch nachvollziehbar erhalten.

## I5. Offline-Nutzung und Hintergrundregeln

1. Welche Ordner und wie viele Nachrichten offline gespeichert werden, als konfigurierbare Vorgabe.
2. Konfliktstrategie für Flags, Move, Delete und Drafts identisch zur Mac-Fachlogik.
3. Mobile Daten und Akku schonen: Pagination, Delta-Sync, Netzwerkwechsel, Background Tasks nur im von iOS erlaubten Rahmen.
4. Keine Zusage von dauerhaft laufender Synchronisierung im Hintergrund.
5. Sichtbare Outbox und Fehlerbehebung für unerledigte Aktionen.
6. Dateischutz und lokale Löschung bei Abmeldung.

## I6. APNs und Mitteilungen

1. Apple Developer Team, Bundle-ID, APNs-Entitlements und Permission-Dialog konzeptionell festlegen.
2. Tarle-Mail-Endpunkt `/api/mobile/push` und vorhandene mobile Push-Regeln auf Tokenregistrierung, Gerätbindung und Widerruf prüfen.
3. Datenschutzgerechte Payloads entwerfen: zunächst ohne Nachrichtentext auf Sperrbildschirm.
4. Notification Deep Links zu Account, Mailbox oder Conversation spezifizieren.
5. Keine doppelten Alerts zwischen Client-Polling und Push.
6. Fokusmodus, Benachrichtigungskategorien, Badge-Zähler und Stummschaltung einplanen.

**Abnahme:** Jeder Push- und Token-Lebenszyklus ist beschrieben, auch bei Gerätewechsel und Abmeldung.

## I7. Mobile Erweiterungen aus Tarle Mail Web

**Kalender:** Agenda als mobiler Einstieg, Tag/Monat, Zeitzonen, Einladungen, Serientermine und Systemkalender-Berechtigungen nur bei konkretem Bedarf.

**Booking:** Buchungsarten und Verfügbarkeiten verwalten, Buchungslink über Share Sheet teilen, Gästeansicht mobil prüfen.

**Drive:** Dateien und Ordner, Upload aus Files, Vorschau mit Quick Look, Export und Link teilen, Zustände für große Dateien und schlechte Verbindungen.

**KI/MCP:** Kompakte Assistenzansicht, eindeutige Berechtigungsdialoge und Bestätigung vor externen Aktionen.

**Administration:** Nur nach Rechte- und Screenprüfung, für sehr komplexe Aufgaben gegebenenfalls zunächst informative Mobile-Ansicht statt riskanter Vollkonfiguration.

## I8. Apple-spezifische Qualität

1. VoiceOver, Dynamic Type, hoher Kontrast und Reduced Motion.
2. Safe Areas, Dynamic Island und Tastatur, falls verbunden.
3. iPhone SE beziehungsweise kleine Displayklassen, Standard- und große iPhones, iPad Split View und Rotation.
4. Touchflächen, Fehlertoleranz von Swipe und Abbruch von Gesten.
5. Licht/Dunkel, Lokalisierung und längere deutsche Texte.
6. Energiebedarf, Mobilfunknutzung, Dateigrößen und Speicherverbrauch.

## I9. Mobile Freigabegate

Vor dem späteren Codieren müssen vorliegen: Screenflows für iPhone und iPad, eindeutig gemappte Mac-Funktionen, API-Verträge, Auth-Scopes, Offline- und Push-Spezifikation, Accessibility- und Testfälle sowie eine Liste bewusst unterschiedlicher Plattforminteraktionen.

**Nicht in dieser Phase:** Swift-Dateien, SwiftUI-Ansichten, Xcode-Projekte, Tests oder installierbare Apps.
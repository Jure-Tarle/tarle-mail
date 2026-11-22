# Feature-Matrix: Tarle Mail Web zu macOS und iOS

**Quelle:** Tarle Mail Web Commit `23a2df6100047846dd4869b7db96c5ae6100d324`, README, NOTICE, docs/api.md und relevante Routen. Diese Matrix ist ein *Planungsinventar*, keine Aussage über implementierte native Funktionen.

Legende: P1 Kern für erste native Mail-Nutzung, P2 ausgebaute Mail, P3 Tarle-Mail-Suite, P4 Administration oder optional. Status aller nativen Funktionen: **geplant**.

| Web-Funktion | Geplante macOS-Umsetzung | Geplante iOS-Umsetzung | Prio / Quelle |
| --- | --- | --- | --- |
| Kontoanmeldung, App-Passwörter, MFA | Native Kontoanlage, Schlüsselverwaltung | Native Geräteanmeldung, MFA, Schlüsselwiderruf | P1 / auth/device, JMAP |
| Mehrere Domains und Accounts | Account- und Identitätsumschaltung | Kompakte Kontoauswahl | P1 / JMAP |
| Persönliche, gemeinsame Postfächer, Rechte | Sidebar, geteilte Accounts mit Rechten | Ordner- und Rechteauswahl | P1 / Mailbox/get |
| Inbox, Sent, Drafts, Trash, Spam, Archive | Drei-Spalten-Mail | Liste und Detailansicht | P1 / Email, Mailbox |
| Threads, Markierungen, Verschieben | Conversation-Ansicht, Mehrfachauswahl | Conversation-Ansicht, Gesten | P1/P2 / JMAP und Web |
| Suche, Filter, Labels, Regeln | Suchfeld und native Filteroberfläche | Suchscreen und Filterchips | P2 / JMAP + REST prüfen |
| Versand, Antwort, Weiterleitung, Cc/Bcc | Vollständiger Composer | Sheet mit Empfängerauswahl | P1 / EmailSubmission |
| Anhänge und HTML | Drag & Drop, Quick Look, sichere Ansicht | Files Picker, Share Sheet, Vorschau | P1/P2 / JMAP blobs |
| Signaturen, Templates, Quick Replies | Menü- und Composer-Aktionen | Kompakte Vorlagenauswahl | P2 / Web-API prüfen |
| Snooze, Scheduled Send, Undo Send | Message- und Composer-Aktionen | Swipe, Sheet und Hinweis | P2 / Web-API prüfen |
| Auto-Reply, Forwarding, Follow-ups | Native Einstellungs- und Aufgabenansicht | Mobile Konfiguration und Status | P2 / Web-API prüfen |
| BIMI und Bildschutz | Vertrauenswürdige Absenderhinweise | Absenderhinweise, Bildschutz | P2 / serverseitig |
| Kontakte, Aliases, Catch-all | Identitätsmanagement | Konto und Alias-Auswahl | P2 / Web-API prüfen |
| Kalender, Zeitzonen, Einladungen | Native Kalenderansichten | Native Agenda/Tag/Monat | P3 / api/calendar |
| Öffentliche Booking-Seiten und Hosts | Termine verwalten und Link teilen | Termine verwalten und Link teilen | P3 / api/booking |
| Drive, Ordner, Upload, Sharing | Datei-Browser mit Drag & Drop | Datei-Browser mit Files-Integration | P3 / api/drive |
| KI-Agenten, MCP, Entwürfe | Optionales Assistenzpanel mit Freigaben | Assistenzbereich mit Bestätigungen | P3 / agent, mcp |
| Cloudflare-Domains, DNS, Routing | Optionaler Admin-Bereich | Optionaler kompakter Admin-Bereich | P4 / api/v1 |
| Versandprovider, Limits, Fallbacks | Status und Einstellungen nach API-Vertrag | Status und Einstellungen nach API-Vertrag | P4 / docs/providers.md |
| Audit, Backups, Usage, Webhooks | Optionaler Admin-Bereich | Optionaler Statusbereich | P4 / api/admin |
| Passkeys und zwei Faktoren | Plattformkonforme Anmeldung nach Serververtrag | Plattformkonforme Anmeldung nach Serververtrag | P1/P2 / auth |
| Mehrsprachigkeit, Branding, Dark Mode | Tarle Mail + macOS Konventionen | Tarle Mail + iOS Konventionen | P2 |
| Paymug-Aktivierung | Nicht integrieren | Nicht integrieren | VERBOTEN / NOTICE |
| Destruktives Upstream-Auto-Update | Nicht integrieren | Nicht integrieren | VERBOTEN / NOTICE |

**Offene technische Validierung:** Nicht alle Features sind über JMAP erreichbar. Besondere Web-Routen sind zum Teil sessionbasiert, deshalb vor Umsetzung zwingend API-Scopes und einen zulässigen nativen Auth-Pfad prüfen. Alle fehlenden oder inkompatiblen Routen als Backend-Aufgabe dokumentieren, nicht umgehungsweise über Admin-Keys lösen.
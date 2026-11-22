# Sicherheitsanforderungen an beide nativen Apps

Dieses Dokument beschreibt Anforderungen, keine bereits implementierten Sicherheitsmaßnahmen.

## Anmeldung

- Tarle Mail kann unter `POST /api/auth/device` einen `jmap`-spezifischen Device-Key ausstellen; TOTP und Recovery-Code-Challenges werden unterstützt. Nicht alle passkey-pflichtigen Konten können über das Passwortverfahren angemeldet werden.
- Alternativ ist ein JMAP-App-Passwort aus den Tarle-Mail-Einstellungen vorgesehen.
- Credentials und Refresh-/Device-Schlüssel später nur im Apple Keychain speichern. Geräteabmeldung muss Schlüsselentzug am Server berücksichtigen.
- Cloudflare Access schützt Webpfade. JMAP, Device-Login und einige weitere API-Clients sind ausdrücklich im Bypass, benötigen aber eigene serverseitige Authentifizierung. Bypass niemals als fehlende Auth interpretieren.

## Daten und Netzwerk

- HTTPS in Produktion; keine unkontrollierten Redirects mit Authorization-Header.
- Keine Passwörter, E-Mail-Inhalte oder Cloudflare-Tokens in Telemetrie, Crash-Logs und Repository.
- Serverrechte und Einschränkungen geteilter Postfächer immer beachten.
- HTML-Nachrichten nur sicher sanitisiert, Remote-Bilder zunächst blockiert, Phishing- und Linkdarstellung erkennbar.
- Download-, Share- und Booking-Links können sensible Daten offenlegen; nur dokumentierte Freigabewege nutzen.
- Lokale Offline-Daten nur mit definiertem Schutz, Löschkonzept und Backup-Verhalten.
- Push-Payloads datensparsam entwerfen, Permission-Dialog erst im sinnvollen Nutzungskontext.
- Bei Zeitüberschreitung des Sendens keine blinde Wiederholung mit Risiko eines Doppelversands.

## Scope-Grenzen

`jmap` allein reicht nicht automatisch für Kalender, Drive, Admin und MCP. Für `/api/calendar/events` existieren `calendar:read` und `calendar:write`; Einladungssendungen benötigen zusätzlich Versandrechte. Für jede andere Route Berechtigung und externen API-Zugriff gesondert bestätigen.

## Produktvorgaben

Die entfernten Paymug-Aktivierungsmechanismen und die destruktive Upstream-Update-Funktion dürfen nicht zurückkehren. Herkunft und Lizenz der Komponenten bleiben trotzdem zu beachten.
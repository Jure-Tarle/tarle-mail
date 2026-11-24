# Sicherheitsanforderungen an beide nativen Apps

Dieses Dokument beschreibt die Anforderungen und, wo vorhanden, wie der Code sie erfüllt. **Stand 24.11.2026:** Die Maßnahmen unten sind im Code umgesetzt, soweit nichts anderes steht. Der Gesamtdiff wurde am 24.11.2026 geprüft (`docs/qa/security-review-2026-11-24.md`: drei Befunde, alle behoben). Nicht geprüft sind der Server-Teil im Web-Repo und alles, was ein Gerät oder einen APNs-Schlüssel braucht.

## Anmeldung

- Tarle Mail kann unter `POST /api/auth/device` einen `jmap`-spezifischen Device-Key ausstellen; TOTP und Recovery-Code-Challenges werden unterstützt. Nicht alle passkey-pflichtigen Konten können über das Passwortverfahren angemeldet werden.
- Alternativ ist ein JMAP-App-Passwort aus den Tarle-Mail-Einstellungen vorgesehen.
- Credentials und Device-Schlüssel liegen nur im Apple Keychain (`TMAuth`, auf macOS im Login-Keychain). Die Abmeldung entzieht den Schlüssel am Server und entfernt danach alles, was die App für das Konto gespeichert hat: Datenbank, Anhang-Cache, Drive-Warteschlange und -Kopien, Entwürfe samt Sicherung, auf macOS Bookmarks und Verfassen-Schnappschüsse (`AppEnvironment.onSignOut`, Commit `7428011`).
- Der Admin-Token (12 Stunden) liegt nur im Speicher (`AdminContext`), nie auf der Platte. Er und der Geräteschlüssel werden bei Weiterleitungen auf eine andere Herkunft entfernt (`RequestDelegate.credentialHeaders`, Commit `8ad446e`).
- Cloudflare Access schützt Webpfade. JMAP, Device-Login und einige weitere API-Clients sind ausdrücklich im Bypass, benötigen aber eigene serverseitige Authentifizierung. Bypass niemals als fehlende Auth interpretieren.

## Daten und Netzwerk

- HTTPS in Produktion; Zugangsdaten gehen nur über HTTPS. Bei einer Weiterleitung auf eine andere Herkunft fallen `Authorization` und `X-Tarle-Admin-Token` weg.
- Keine Passwörter, E-Mail-Inhalte oder Cloudflare-Tokens in Telemetrie, Crash-Logs und Repository.
- Serverrechte und Einschränkungen geteilter Postfächer immer beachten.
- HTML-Nachrichten werden sanitisiert (`TMMailContent`) und in einem eingeschränkten WKWebView gezeigt; Remote-Bilder sind blockiert und laufen nur nach Freigabe über den Server-Proxy, den die App mit dem Schlüssel aufruft, nie die Web-View. Ein angetippter Link läuft durch `LinkPolicy` (nur sichere Ziele) und wird vor dem Öffnen bestätigt.
- Download-, Share- und Booking-Links können sensible Daten offenlegen; nur dokumentierte Freigabewege nutzen.
- Lokale Offline-Daten liegen im Konto-Ordner der App mit Speichergrenzen je Ordner. „Lokale Daten löschen“ entfernt sie ohne Abmeldung, die Abmeldung entfernt sie samt allem anderen. Backup-Verhalten der Plattform ist nicht gesondert geprüft.
- Push-Payloads sind datensparsam: die Vorschau ist mit dem Gerätschlüssel verschlüsselt (`mf.enc`), ohne Vorschau steht nur „Neue Nachricht“. Der Permission-Dialog kommt erst nach dem ersten Öffnen eines Eingangs mit Erklärung. **Der Push-Weg ist ausgeschaltet** (`TMPushRegistration` = `NO`), bis Team und APNs-Schlüssel des Projektinhabers vorliegen; bis dahin gibt es lokale Mitteilungen. Die iOS-Aktionen der Mitteilung (Antworten, Archivieren, Als gelesen) verlangen ein entsperrtes Gerät (`.authenticationRequired`).
- Bei Zeitüberschreitung des Sendens keine blinde Wiederholung: Die Outbox sucht die Mail über die Client-`Message-ID`, bevor sie erneut sendet (B12 im Web-Repo).
- Die iOS-App hat eine optionale Face-ID- oder Touch-ID-Sperre. Die macOS-App hat keine eigene Sperre; die Mac-Sperre genügt.

## Scope-Grenzen

`jmap` allein reicht nicht für Extras, Einstellungen, Kontakte, Drive und Verwaltung. Die Web-Seite vergibt dafür die Scopes `mail:extras`, `settings`, `contacts` und `drive` an den Geräteschlüssel; die Apps blenden Bereiche aus, deren Scope fehlt (ein App-Passwort-Konto sieht nur Mail). Die Verwaltung (`admin:users`, `admin:domains`, `admin:system`) trägt nie der Geräteschlüssel, sondern ein kurzlebiger Admin-Token nach Passwort und zweitem Faktor. Die Rechte prüft der Server bei jeder Anfrage gegen die aktuelle Rolle; die Apps sperren Aktionen zusätzlich nach den Rechten, die der Server meldet. Kalender und Booking sind zurückgestellt (`calendar:read`, `calendar:write` werden nicht genutzt).

Zugangsdaten, Passkeys, TOTP-Einrichtung, App-Passwörter, API-Schlüssel, Branding und die Backup-Wiederherstellung bleiben Web-only; die Apps verlinken dorthin (`WebOnlyAction`).

## Produktvorgaben

Die entfernten Paymug-Aktivierungsmechanismen und die destruktive Upstream-Update-Funktion dürfen nicht zurückkehren. Herkunft und Lizenz der Komponenten bleiben trotzdem zu beachten.
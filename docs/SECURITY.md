# Sicherheit

- Keine Produktionsgeheimnisse, Cloudflare-Tokens oder Postfachinhalte im Git.
- JMAP-App-Passwort in Apple Keychain, niemals in UserDefaults.
- HTTPS verpflichtend, HTTP ausschließlich für loopback-local development.
- JMAP API-URL und Redirects vor Übergabe eines Bearer-Tokens auf gleiche sichere Origin prüfen.
- Cloudflare Access und die Tarle-Mail-API-Scopes niemals umgehen. Der Server ist Autorität.
- Multi-Faktor-Verfahren des Device-Logins nicht verkürzen.
- Remote-HTML als untrusted behandeln, Bildnachladen standardmäßig blockieren; Textansicht des MVP vermeidet das Problem vorläufig.
- Nach Netzwerk-Timeout keine automatische erneute Mail-Submission, bevor Idempotenz und Outbox sauber geklärt sind.
- Offline-Cache künftig mit Datenschutz, Löschung und geschützter Speicherung.
- Push erst nach sauberer APNs-Konfiguration und testbarem Tokenwiderruf.
- Keine automatische Upstream-Ersetzung und keine Paymug- oder künstliche Lizenzprüfung.
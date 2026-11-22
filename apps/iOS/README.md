# iOS und iPadOS

Native iOS/iPadOS-27-App (SwiftUI). Plan: [plans/02-ios-app.md](../../plans/02-ios-app.md).

## Stand (22.11.2026)

Umgesetzt: I1 (TabView mit Sidebar auf dem iPad, Deep Links, Zustandserhalt), I2 (Anmeldung mit AutoFill, TOTP, App-Passwort, optionale Face-ID-Sperre), I3 (Postfächer, Liste mit Swipe-Aktionen, Konversation mit geschütztem WKWebView). In Arbeit: I4/I5 (Organisieren, Suche, Composer, Share Extension). Offen: I6–I11 (siehe Plan).

## Bauen und testen

```bash
scripts/generate-project.sh
xcodebuild test -project TarleMail.xcodeproj -scheme TarleMail-iOS -destination 'platform=iOS Simulator,OS=latest,name=iPhone 17e'
```

Mit dem Startargument `-uiTesting` nutzt ein Debug-Build eine eingebaute Testumgebung ohne Server.

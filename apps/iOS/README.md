# iOS und iPadOS

Native iPhone- und iPad-App nach [plans/02](../../plans/02-ios-app.md). Das Xcode-Projekt entsteht mit `scripts/generate-project.sh` aus `project.yml`.

## Ordner

- `TarleMail/`: die App (Shell, Mail, Reader, Compose, Einstellungen, Support).
- `ShareExtension/`: Share Extension (Text, Links, Bilder, Dateien).
- `Shared/`: Code, den App und Extension beide kompilieren (`SharedHandoff`).
- `TarleMailUITests/`: UI-Tests gegen den eingebauten Fake-Server (`-uiTesting`).

## Share Extension: Übergabeformat

Die Extension schreibt je geteiltem Objekt einen Ordner `Shared/<id>/` in den App-Group-Container `group.<Bundle-Präfix>` (`group.com.tarle.mail`). Darin liegen die kopierten Dateien und zuletzt, atomar, `manifest.json` (`SharedManifest`: `id`, `createdAt`, `title`, `text`, `urls`, `files`). Ein Ordner ohne Manifest gilt als unvollständig und wird ignoriert. Die App liest die Ordner beim Start und wenn sie aktiv wird, öffnet je Objekt einen Composer und löscht den Ordner, sobald die Nachricht gesendet oder verworfen ist.

Die App Group braucht ein Entwicklerkonto: `group.com.tarle.mail` muss einmal für App und Extension angelegt werden (beide `.entitlements` nennen sie). Ohne Team gibt es den Container nicht; dann zeigt die Extension „Teilen ist in diesem Build nicht eingerichtet“, und die App läuft unverändert weiter. Die Extension kopiert Dateien auf die Platte und lädt sie nicht in den Speicher, damit sie unter dem Speicherlimit von Extensions bleibt.

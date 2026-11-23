# Localization check (iOS and macOS)

Date: 2026-11-23. Languages: English (source) and German. English may equal the key; every user-visible key needs a German translation.

## Repeatable check

`scripts/check-localization.sh` builds both apps with `SWIFT_EMIT_LOC_STRINGS=YES` (forced for every target, so the shared packages `TMFeatures` and `TMDesign` emit their strings too), reads the `.stringsdata` files and compares them with the catalogs:

| Bundle | Catalog |
| --- | --- |
| iOS app | `apps/iOS/TarleMail/Support/Localizable.xcstrings` (plus `InfoPlist.xcstrings`) |
| iOS Notification Service | `apps/iOS/NotificationService/Localizable.xcstrings` |
| iOS Share Extension | `apps/iOS/ShareExtension/Localizable.xcstrings` |
| macOS app | `apps/macOS/TarleMail/Resources/Localizable.xcstrings` |

It fails (exit 1) when an extracted key

- is missing from its catalog, or has no German value, or the value is not in state `translated`;
- has German format specifiers that differ from the key (`%@`, `%lld`, positional `%1$@`);
- is a count noun (`%lld messages`) without plural variations, or the plural variations lack `one` or `other` in English or German.

It also checks that every `NS...UsageDescription` of the built `Info.plist` has a German value in `InfoPlist.xcstrings`, and prints a warning for catalog keys that no literal produces (see below).

Options: `--no-build` reads the `.stringsdata` already in `TM_LOC_DD` (default `.build/loc-dd`); `TM_LOC_VERBOSE=1` lists every unextracted key. Exemptions are in the script with the reason: the two debug-only UI-test buttons (`Go Offline (Test)`, `Go Online (Test)`) and four counts that are never 1 (fixed picker choices, a constant limit, the server's link lifetime).

## Result of the first run

Before: iOS app 36 problems, macOS app 49. After the fixes: 0 problems in all four bundles.

Fixed in the catalogs:

- iOS: `Cc/Bcc`, `Hide Cc/Bcc`, `Rename Folder`, `%@, not a valid address`, `mail.example.com`, `https://` and the keys the shared packages emit (`Avatar of %@`, `No access`, `Something went wrong`, `Refresh`, `Subject: %@`, `Cc: %@`, `Date: %@`, `On %@, %@ wrote:`, `---------- Forwarded message ----------`, the folder error messages).
- macOS: the sender-info rows (`Signed by`, `Mailed by`, `Sender IP`, `Encryption`, `Domain match`, `Opened`, `First`, `Last`), the routing-rule words (`the address`, `the subject`, `the text`), example placeholders, `Showing messages saved on this device.`, and the same shared-package keys.
- Info.plist: German camera and Face ID prompts (new `apps/iOS/TarleMail/Support/InfoPlist.xcstrings`); before, both prompts were English only.
- Plurals: 15 count nouns now use plural variations in English and German (`%lld messages`, `%lld new messages`, `%lld items`, `%lld days`, `%lld accounts`, `%lld times`, seconds in the retry messages, tracking pixels, contact and message selections). Before, "1 messages" would show. The macOS `%lld messages selected` had only `other`.

Fixed in shared code (the strings reach the screen verbatim, so they were English in the German app): failure messages of the shared models (`LoadFailure`, `AdminFailure`, composer, Drive download, upload queue, sharing, `MailBackend` fallbacks) were bare string literals shown with `Text(verbatim:)`. They are now `String(localized:)`, with German catalog entries in both apps (`Cancelled.`, `The server rejected the request.`, `The folder is not available.` and six more).

The macOS test `forwardKeepsTheAttachmentsAndStartsWithoutRecipients` expected the English forward marker; with the German translation the test host (which follows the Mac's language) produced the German one. The test now compares with `String(localized:)`.

## Not covered by the extraction

25 (iOS) and 34 (macOS) catalog keys are not produced by a literal: the admin validation messages (`.invalid("...")` in `TMFeatures`, localized at display with `String(localized: String.LocalizationValue(key))`) and a few strings kept for dynamic lookups. They stay; the script lists them as a warning. A new `.invalid("...")` literal in the shared models needs a catalog entry by hand: the script cannot see it.

## German layout

`AccessibilityLocalizationUITests` runs the key screens in German (`-AppleLanguages (de) -AppleLocale de_DE`), attaches a screenshot of each (mailbox list, composer, settings, message list, conversation, Drive places and files, administration unlock and home) and runs the system `textClipped` audit. Found and fixed:

- The title of the administration unlock sheet, "Verwaltung entsperren", was cut to "Verwaltun..." between Abbrechen and Entsperren. The title is now a large title (`AdminTab.swift`).

All other screens show the German texts complete on iPhone 17e (compact width). The remaining `textClipped` findings were checked against the screenshots and are listed with the reason in the test.

## Still manual

- Other sheets with two toolbar buttons and an inline title (about 60 places use `.inline`): only the sheets above were walked in German. Walk the admin forms, Send Later, Templates, folder management and the Drive dialogs.
- iPad (regular width, Stage Manager, split view with a narrow window) in German.
- macOS: no German layout run. Check the sidebar, toolbar, settings panes and the admin tables on a real screen.
- Right-to-left layout is not supported and not planned.
- A proofreading pass of the German texts by a native speaker; the address form is not uniform ("du" in most texts, "Sie" in a few, for example the administration unlock footer).

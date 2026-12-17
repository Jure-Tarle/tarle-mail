# iOS accessibility audit

Date: 2026-11-23. Device: iPhone 17e simulator, iOS 27. Tests: `apps/iOS/TarleMailUITests/AccessibilityLocalizationUITests.swift` (`TarleMail-iOS-UITests`), served by the in-app fake server (`-uiTesting`, no network).

## What runs

One walk through nine screens: mailbox list, composer, settings, message list, conversation, Drive places, Drive files, administration unlock, administration home. Each screen gets a screenshot attachment and `performAccessibilityAudit`. All findings of a run are collected and reported together.

| Test | Language, text size | Audit types |
| --- | --- | --- |
| `testAccessibilityAuditOfKeyScreens` | English, default | all |
| `testAccessibilityAuditOfKeyScreensAtLargestDynamicType` | English, AX5 (`-UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityXXXL`) | all |
| `testGermanKeyScreensDoNotClipText` | German, default | text clipped |
| `testGermanKeyScreensAtLargestDynamicType` | German, AX5 | text clipped, Dynamic Type |

Audit types covered by "all": contrast, element detection, hit region (44 pt), sufficient element description (labels), Dynamic Type, text clipped, trait, parent-child.

## Findings fixed in the app

First run: 43 findings at default size, 24 at AX5 (English). The screenshots at AX5 showed the real problems behind them:

| Screen | Problem | Fix |
| --- | --- | --- |
| Message list | At AX5 the avatar and the time squeezed the sender, subject and preview to "G...", "Welco..." and broke the time ("7:57 P / M"). | `MessageRowView`: at accessibility sizes the avatar gives way, the sender, time and subject stack and wrap (3 lines). |
| Conversation | The header cut the sender to "Gr...", the time broke, the buttons "Sender Info" and "Unsubscribe" broke letter by letter, "Details" was smaller than 44 pt. | `MessageCardView`, `SenderInfo.swift`: stacked layout at accessibility sizes, "Details" has a 44 pt hit area, the blocked-content buttons stack. |
| Composer | At AX5 "To" and "Cc/Bcc" overlapped, the sender was cut to "Ada Lov...". "Cc/Bcc" was smaller than 44 pt. | `ComposerView`, `RecipientFieldView`: the title sits above the addresses, the Cc/Bcc button gets its own row at accessibility sizes, 44 pt hit area, the sender wraps. |
| Mailbox list | Rows broke inside words ("Flagge / d"): the scaled icon and the chevron left no room. The sync status line was cut. | Rows show the title only at accessibility sizes (`titleOnlyAtAccessibilitySize`); the status line wraps. |
| Administration home | Same row problem ("Do- / mains"). | Same modifier. |
| Drive files | The file icon overlapped the name, the date was cut to "Nov 23, 20...", the grid icon had a fixed 36 pt size. | Icon minimum width instead of a fixed width, 3 lines at accessibility sizes, `@ScaledMetric` for the grid icon. |
| Sync status line, Drive storage line | Secondary text on the bar material failed the contrast audit ("Contrast failed"). | Primary label color. |
| Administration unlock (German) | The title "Verwaltung entsperren" was cut to "Verwaltun...". | Large title. |

Result after the fixes: all four tests pass.

## Audit findings that are filtered, and why

Every filter is in `verdict(_:screen:)` and `reviewed` of the test, with its reason; nothing is filtered by type alone except the first two rows.

| Finding | Why it is not a defect of the app |
| --- | --- |
| Contrast and Dynamic Type of the buttons in the navigation bar (Cancel, Done, Edit, Select, Unlock) | The system draws them on Liquid Glass. It does not scale their font with Dynamic Type, and the audit cannot measure contrast against the material behind them. Matched by element type button and a position in the top 130 pt. |
| Status bar | System. |
| "Text clipped" on the composer sender, the Settings row "Add Account", the footer of the unlock sheet, one unnamed element of the mailbox list | The audit says "may be clipped at larger Dynamic Type sizes". The screenshots show the text complete at default size, and at AX5 it wraps. Reviewed one by one, keyed by screen and label. |
| "Text clipped" on the title of the composer sheet ("New Message") | The audit's guess: at default size the title is readable between Cancel and `…`/Send. At accessibility sizes the bar title is removed and the form shows it as a heading (fixed 24.11.2026). |
| "Dynamic Type partially unsupported" on the Settings rows (General, Reading, Compose, Swipe Actions, Add Account) | Plain `NavigationLink` and `Label` rows without a fixed font; at AX5 the same rows are not reported and the screenshot shows them large. |
| "Hit area too small" and "potentially inaccessible text" in the conversation | They come from the message body, the sender's HTML in a web view laid out by WebKit. |
| "Contrast failed" on the footer of the unlock sheet | The system draws Form footers in its own secondary color. |
| "Contrast failed" on the sync status line of the mailbox list | It fails with the primary label color too (Drive's storage line passes with it), so the audit's sample of the background behind the bar (list rows, floating button) is what varies. Check by hand. |
| iPad: "Contrast failed" on the rows of the open sidebar (mailbox list, Drive places) | In portrait the sidebar is glass over the dimmed message or file list. The audit samples the dimmed list under it. The screenshots show the rows dark on light glass. Filtered by screen on the iPad only (`1 mailbox list`, `6 Drive places`). |
| iPad: "Dynamic Type partially unsupported" on a UILabel without an element | The floating tab bar of the iPad is the system's; its labels do not scale (screenshots at the largest size). Filtered on the iPad when the finding has no element. |
| iPad: buttons of the bar in a form sheet (Done, Cancel, Unlock) | Same Liquid Glass reason as the bars of the main window; the sheet's bar lies lower than the 220 pt limit, so these are found by a query on the navigation bars. |
| iPad: "Text clipped" on the Drive search field, the title "All Inboxes" / "Alle Eingänge", the preview of the open message, the unread counts | The audit's guess for system views; complete on the screenshots at the default and the largest size. Keyed one by one in `reviewed`. |
| iPad: "Potentially inaccessible element/text" without an element on the Settings and unlock sheets | Text of the app behind the form sheet (dimmed). Keyed by screen. |
| "Contrast nearly passed" and "Contrast failed" without an element | See "Open". Listed in the attachment `known contrast findings` of each run, not failed. |

## Fixed after the first audit (24.11.2026)

- Selected rows (iPad, lists with a selection): the secondary text of a highlighted row was the fixed dark grey on the blue selection. `TMSecondaryStyle` (`.foregroundStyle(.tmSecondary)`, TMDesign) reads `backgroundProminence`: in a highlighted row it is the primary style at 85 % (white on the selection, about 5:1 on the accent; the system's own `.secondary` is about 3.3:1 and the audit failed it), otherwise `TMColor.secondaryLabel`. Used in the message rows, the mailbox counts, the contact rows and the Drive rows. Checked on the iPad screenshot of a selected message row and by the audit of the conversation screen, where the open message is the selected row.
- iPad, largest text size: the floating tab bar scrolls and the first tap on Administration only scrolled it into view; the test taps again (the unlock sheet then appears). Not an app defect.
- Secondary text uses a darker grey on iOS (`TMPalette.secondaryLabelLight` #5F6368, `secondaryLabelDark` #BDC1C6, at least 4.5:1 on every system background, tested in `TMDesignTests`); "contrast nearly passed" no longer appears. macOS keeps the system grey because it adapts to selected rows.
- The floating compose button sits in a bottom inset above the sync status line and no longer covers it.
- The composer bar is Cancel, title, `…`, Send (Attach moved into `…`); at accessibility sizes the title is a heading in the form.
- Administration uses an inline title at accessibility sizes.

## Open

1. **Contrast failures without an element.** The audit reports a few failures it cannot attribute (mailbox list, message list, Drive). They are in the attachment of each run; they probably belong to the floating compose button and to bars. Check them by hand with the Accessibility Inspector.
2. **Large titles at AX5 on other screens.** Administration now uses an inline title at accessibility sizes; other long large titles were not checked.
3. **Other screens.** Only the nine above are audited. Not covered: search, contacts, the Drive dialogs and sharing, all admin forms and sheets, Send Later, Templates, folder management, onboarding.

## Still manual

- VoiceOver on a real device: reading order, rotor actions, swipe actions through "Actions", the composer tokens, the reader's web content, announcements of toasts and the undo notice.
- Switch Control, Voice Control (names of buttons for "Tap ..."), Full Keyboard Access.
- iPad: Stage Manager, Split View and Slide Over with narrow windows, the sidebar adaptive layout at AX sizes, pointer.
- Hardware keyboard: shortcuts, tab order, the composer and the list.
- Dark mode with Increase Contrast, Reduce Transparency, Reduce Motion, Bold Text, Button Shapes, Smart Invert.
- Dynamic Type through the Control Center slider while the app runs (the tests set the size at launch).

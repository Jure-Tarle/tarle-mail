# macOS accessibility: code-level pass

Date: 2026-11-23. Scope: `apps/macOS/TarleMail`. No UI test was run on the Mac (the macOS XCUITests take over the screen); this is a read of the code, so everything under "Still manual" needs a person with VoiceOver.

## What was checked

- Every `Image(systemName:)` (44 places) and what surrounds it: a button label, a `Label` icon, or decoration.
- Every `Button`, `Menu` and `Toggle` whose label is only an image.
- `labelsHidden()` pickers, toggles and fields, which lose their visible title.
- `onTapGesture` on views that are not buttons.
- Fixed font sizes (`.font(.system(size:))`), which do not follow the user's text size.

## Result

| Check | Result |
| --- | --- |
| Icon-only buttons without a label | None. Each has `accessibilityLabel`: attachment remove button, recipient token remove button, mailbox access radio buttons, Drive transfer buttons (`TransfersView`), the transfer options and reminder options menus, the account menu, the outbox button ("Outbox, N waiting"). |
| Decorative icons | Marked `accessibilityHidden(true)` where they sit next to text; icons inside a `Label` are hidden by the system. |
| Hidden-title controls | `labelsHidden()` is used on controls that were created with a title (`Picker("Domain")`, `Toggle("Enabled")`, `DatePicker("Snooze until")`, `Picker("Access")`), so VoiceOver still reads the title. |
| Tappable rows that are not buttons | One: the command palette rows (`CommandPalette.swift`, `onTapGesture`). **Fixed**: the rows now carry `.accessibilityAddTraits(.isButton)`. |
| Fixed font sizes | One: the 44 pt file icon of the Drive inspector. It is decorative (`accessibilityHidden`); macOS has no Dynamic Type, so nothing to change. |

## Still manual: VoiceOver walkthrough on a Mac

Turn VoiceOver on (Command-F5) and walk these flows with the keyboard only. Check that every control is announced with a name and role, that the order follows the visual order, and that focus never gets lost.

1. Onboarding: server, credentials, second factor, app-password path, error messages are announced when they appear.
2. Main window: sidebar, message list, reader, the three columns reachable with VoiceOver navigation; the unread state and the flag are part of a message row's spoken label.
3. Message list: row actions (archive, delete, flag, snooze) through the rotor and the context menu; bulk selection announced ("3 items selected").
4. Reader: header, details, blocked-content banner and its buttons, attachments, Sender Info and Unsubscribe.
5. Composer: recipient tokens (add, remove, invalid), the Cc/Bcc rows, Send, the undo notice after sending, attachments.
6. Command palette (Command-K): field, list, selecting and running a command with Return.
7. Drive: the file table, the inspector, sharing sheet (including the "link never expires" warning), the transfers popover.
8. Contacts and Administration: tables, forms, the one-time webhook secret sheet.
9. Settings: every pane; popovers and sheets must return focus to the control that opened them.
10. Menu bar items and their keyboard shortcuts; full keyboard access (System Settings, Keyboard).
11. Contrast and Increase Contrast / Reduce Transparency / Reduce Motion in light and dark mode.

The Mac app has no automated accessibility audit. If one is wanted later, the same `performAccessibilityAudit` approach as on iOS works in a macOS UI test, run by the owner on a free screen.

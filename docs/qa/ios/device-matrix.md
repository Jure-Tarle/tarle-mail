# iOS device matrix (plans/02 I11.1)

Runs of 24.11.2026 on private simulators of Xcode with iOS 27.2: iPhone 17e and iPad Pro
11-inch (M5), portrait. Language and region are fixed to English by the scheme. The UI plan is `E2E` (58 tests: 54 in
`TarleMailUITests`, 4 in `AccessibilityLocalizationUITests`), the unit plan `Unit`.

## iPhone 17e

| Suite | Result |
| --- | --- |
| Unit tests (`Unit` plan, Swift Testing) | 91 tests in 21 suites passed (5 new: Save to Drive) |
| UI tests (`E2E` plan) | Full run on an erased simulator: 58 started, 54 passed, 3 failed, 1 hung. The four were run again alone and passed: `testAccessibilityAuditOfKeyScreensAtLargestDynamicType` (the audit's contrast sample of the "Shared mailbox ticket" row, known flake of the message list), `testAdminUsersSearchAndCreate` ("the search did not take the keyboard", first use of the keyboard on a fresh simulator), `testAppPasswordAccountHidesExtrasContactsAndServerSettings` (hung for 10 minutes in the onboarding, the app never became idle; passed in 33 s alone), and `testSaveToDriveOfflineSaysSo` (a defect of the test, fixed: it went through Settings, which the iPhone reaches from the list only) |

## iPad Pro 11-inch (M5)

Run on a private simulator erased before the run, portrait, English. The UI suite was written for the iPhone; the helpers in
`TarleMailUITests/DeviceSupport.swift` know the iPad: the tabs sit in the floating bar at the top (found by the symbol
identifier and label, `tabBars` does not return it), and in portrait the mailbox list and the Drive places are a sidebar that
starts collapsed (`revealMailboxList`, `revealSidebar`, `hideSidebar`). With no stored selection the Mail tab opens on All
Inboxes, as Mail does (`AppRouter.selectDefaultMailbox`).

| Suite | Result |
| --- | --- |
| UI tests (`E2E` plan) | Full run on an erased simulator (R10): 58 tests, 58 passed, 0 failed (1860 s) |

Before R9 the same suite had 8 failures on the iPad (53 tests, 45 passed). What each one was, and what changed:

| Test | Cause | State |
| --- | --- | --- |
| `testCommandRRepliesToTheOpenMessage`, `testDraftSurvivesTermination` | A composer window of an earlier test comes back at the next launch (below). | Fixed: pass. |
| `testComposeSendAndUndo` | Listed with the same cause before; it failed for other reasons after R9 (below). | Fixed in R10: pass. |
| `testOnboardingHappyPath` | After a sign-in the iPad shows the system alert "Save Password?" ("Passwort sichern?", in the language of the system, not of the app). It is an alert in the hierarchy of the app, not of Springboard; the helper looked in Springboard. Leaving out the `textContentType` of the fields does not stop it (tried, not kept). | Fixed: `dismissSavePasswordPrompt` looks at `alerts` of the app for "Not Now" or "Später". |
| `testAccessibilityAuditOfKeyScreens` (42 findings), `testGermanKeyScreensDoNotClipText` (7) | Reviewed one by one against the screenshots, see `docs/qa/ios/accessibility.md`. One real defect: the secondary text of the selected message row (below). The rest are the audit sampling the dimmed list under the glass sidebar, system views, or text behind a form sheet. | Fixed or filtered with a reason: pass. |
| `testAccessibilityAuditOfKeyScreensAtLargestDynamicType`, `testGermanKeyScreensAtLargestDynamicType` | "the unlock sheet did not appear": at the largest text size the floating tab bar of the iPad is wider than its frame and scrolls. The first tap on Administration (the last tab, half outside the bar) only scrolls the bar, the second selects it. Not an app defect. | Fixed in the test: it taps a second time when the sheet is not there. |

### Restored composer windows

The composer is a window on the iPad (plans/02 I5.1). The system keeps the scene session of a window after the app ends and
restores it at the next launch, in front of the main window. The tests now start from one window:

- `setUp` terminates the app, and every launch passes `-uiDiscardScenes` (DEBUG, with `-uiTesting`).
- A restored composer (a `ComposeWindowRoot` whose request this process did not open) renders nothing, so no element of it can
  match a query; it brings the main window forward (at a launch only the front scene is connected).
- The main window, once its scene is active, asks the system to destroy every other scene session (`UITestScenes`). Whether
  the system ends the blank windows at once is not proven: the suite passes because they are blank; they can still be in the
  hierarchy as empty windows.

Verified in the suite, not only by hand: `testCommandNOpensTheComposer` leaves a composer open, the next test
(`testCommandRRepliesToTheOpenMessage`) found two `composer-subject` before and finds one now; `testDraftSurvivesTermination`
ends the app with an open composer and gets the resumed draft.

### `testComposeSendAndUndo` on the iPad (R10)

Three runs failed after R9 at the tap on the Undo toast; the toast was gone and the hierarchy showed "Message sent" and a
second window "Preparing message…". Three causes, found with log lines in the coordinator and the window (the time stamps of one
run: send 22:24:15, `dismissWindow` at once, "sent" 10 s later, then the composer session was created again):

1. **Product defect: the closed composer window stayed alive.** `ComposeWindowRoot.close()` called `dismissWindow(id:value:)`;
   the system kept the scene (the composer fields stayed in the accessibility tree for the 10 s of the send, the window was
   only hidden behind the main window). When the coordinator released the session after "sent", the window rebuilt its body,
   `session(for:account:)` created a new `ComposeSession` for the released request, and the window showed "Preparing message…"
   with no way to close it but the window switcher. A person on the iPad would see that window in the window switcher / Stage
   Manager after every send from a composer window. Fixed: `close()` marks the root as closed (it renders nothing and builds no
   session) and destroys the scene session with `UIApplication.requestSceneSessionDestruction`; `dismissWindow` stays as the
   fallback when the session is not known yet. The test now also asserts that no "Preparing message…" is left after the send.
2. **Test defect: `-uiUndoDelay` was ignored.** `ComposerModel.loadPreferences()` replaces the undo delay with the account's
   compose setting, which the fake server always answered with 10 s. The launch argument (25 s on the iPad) never reached the
   composer; the test lost the race against the 10 s (`waitForNonExistence` of the composer took ~9 s because the old window
   was still alive, see 1). The fake extras server now starts with `-uiUndoDelay` as its `undoSendSeconds`.
3. **Product defect found on the way: Undo opened the old window.** SwiftUI keeps one window per `ComposeRequest` value; after
   Undo the request was equal to the one of the closing window, so `openWindow` only activated the closed one (blank) and the
   composer did not come back. Each reopening now has its own value (`ComposeRequest.reopened`, counted per session).

Closing a composer window left the app on the Home Screen in the simulator earlier; `ComposeWindowRoot.close()` activates
another window before it closes the composer; still to check on a device.

### Product changes found on the iPad

- The conversation hid the tab bar on every size (written for the iPhone). The iPad keeps its bar at the top now; the
  iPhone is unchanged (`ConversationView`, size class).
- Toasts sit in the safe area of each tab and no longer at a fixed 96 pt (`ToastOverlay`, per tab content).
- Reduce Motion: the toast, the new-mail pill, the card and detail expansions, the snooze date picker, the Cc/Bcc fold and
  the edit mode use a cross-fade or no animation when the setting is on.
- With All Inboxes opened at launch, the notification explanation (plans/02 I7.3) appears on the iPad right after the
  first launch and not after a tap on a mailbox.
- Secondary text in a selected row was a fixed dark grey on the blue selection since `TMColor.secondaryLabel` became a fixed
  grey on iOS. `TMSecondaryStyle` (`.tmSecondary`) follows `backgroundProminence`; it is used in the message, mailbox, contact
  and Drive rows. Checked on the iPad screenshot of a selected message row.
- Reader: "Save to Drive" for stored attachments (menu next to the attachment and its context menu; toast with "Show in Drive").

- "New Message" (plans/02 I5.1: bottom bar on the iPhone, toolbar on the iPad): the floating round button showed on the iPad
  over the mailbox rows of the sidebar column, because the columns of the split view report the compact size class. The
  two lists now decide by their `MailRowStyle`: `.push` (iPhone stack) keeps the floating button, `.select` (iPad split view)
  has a toolbar button (`square.and.pencil`) in the message list column only. The identifier stays `compose-button`.

Screenshot: `screenshots/ipad-launch-portrait.png` (earlier run, before the default selection).

## Hardware keyboard on the iPad (I11.1)

`MailCommands` publishes the Mac shortcuts (plans/01 section 2) as `.commands`. They show in the ⌘-hold overlay and the
menu bar. ⌘R is "Reply" as in Mail, so "Get New Mail" is on ⇧⌘N.

| Action | Shortcut | Action | Shortcut |
| --- | --- | --- | --- |
| New Message | ⌘N | Move to Spam | ⇧⌘J |
| Search | ⌘F | Mark read/unread | ⇧⌘U |
| Get New Mail | ⇧⌘N | Flag/unflag | ⇧⌘L |
| Reply | ⌘R | Next message | ⌘] |
| Reply All | ⇧⌘R | Previous message | ⌘[ |
| Forward | ⇧⌘F | Archive | ⌃⌘A |
| Delete | ⌘⌫ | | |

Proven in UI tests: ⌘N and ⌘R. The other items share the same code path (`KeyboardActions`) and are not each pressed in
a test. Still to check by hand on a device with a keyboard: the ⌘-hold overlay lists the menus "Message" and "Mailbox";
a message action is greyed out while no message is open; ⌘⌫ in the trash asks before deleting.

## Background uploads (I8.3): what the simulator cannot prove

Proven in simulator tests: a part leaves the app as an upload task of a background `URLSession` from a file with the
account key, success and the error answers (413, 401) map to the errors of the API client, the part file is gone
afterwards, cancelling the task cancels the transfer (`DriveBackgroundTests`, loopback server); after a restart the queue
sends only the parts the server does not hold and completes an upload whose parts all arrived while the app was dead
(`UploadTransportTests`, `UploadQueueModelTests`).

Needs a device (steps):

1. Sign in with a Drive account, start an upload of a file of about 200 MB over a slow network, switch to the Home screen
   and lock the device. After some minutes unlock: the file is in Drive and the queue shows it done.
2. Start the same upload, force-quit the app from the app switcher while a part is sending. The system should relaunch
   the app in the background (`application(_:handleEventsForBackgroundURLSession:)`) and the upload finishes without
   opening the app.
3. Turn the network off mid-upload: the item stays "uploading" (the task waits for connectivity) and goes on when the
   network is back.
4. Low Power Mode and Background App Refresh off: note whether the system still wakes the app for the next part.

A file moves forward one part per wake-up of the app (the part size is the server's). The system may delay the wake-up;
no guarantee beyond what iOS gives background sessions.

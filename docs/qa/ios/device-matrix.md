# iOS device matrix (plans/02 I11.1)

Run of 24.11.2026 on the simulators of Xcode with iOS 27.2: iPhone 17e and iPad Pro 11-inch (M5), each a private
device, portrait. Language and region are fixed to English by the scheme.

## iPhone 17e

| Suite | Result |
| --- | --- |
| Unit tests (`TarleMail-iOS-Tests`, Swift Testing) | 86 tests in 20 suites passed |
| UI tests (`TarleMail-iOS-UITests`) | 53 tests: 52 passed in the full run on an erased simulator; `testAccessibilityAuditOfKeyScreensAtLargestDynamicType` reported one contrast finding on the "Shared mailbox ticket" row (4 message list) and passed when run again alone (audit sampling, not reproducible) |

## iPad Pro 11-inch (M5)

Run of 24.11.2026 on a private simulator erased before the run, portrait, English. The UI suite was written for the
iPhone; the helpers in `TarleMailUITests/DeviceSupport.swift` now know the iPad: the tabs sit in the floating bar at the
top (found by the symbol identifier and label, `tabBars` does not return it), and in portrait the mailbox list and the
Drive places are a sidebar that starts collapsed (`revealMailboxList`, `revealSidebar`, `hideSidebar`). With no stored
selection the Mail tab now opens on All Inboxes, as Mail does (`AppRouter.selectDefaultMailbox`).

| Suite | Result |
| --- | --- |
| UI tests (`TarleMail-iOS-UITests`) | 53 tests: 45 passed, 8 failed (below) |

Before the helpers knew the iPad, 11 of 16 tests of the mail-flow subset failed on a simulator that was not erased between tests.

### What still fails on the iPad

| Test | Cause |
| --- | --- |
| `testCommandRRepliesToTheOpenMessage`, `testComposeSendAndUndo`, `testDraftSurvivesTermination` | An old composer window is still in the hierarchy next to the new one ("Multiple matching elements" for `composer-subject`, or the first match is the old, empty one). See "Restored composer windows". |
| `testOnboardingHappyPath` | After a sign-in the iPad shows the system sheet "Save Password?" over the app. `dismissSavePasswordPrompt` looks for its button in Springboard; the sheet was still there in the full run, so it is not known whether Springboard exposes it. |
| `testAccessibilityAuditOfKeyScreens` (42 findings), `testGermanKeyScreensDoNotClipText` (7) | The audit now runs through all nine screens on the iPad. The findings are new ones of the iPad layout and are not reviewed: contrast of every row of the sidebar (the audit samples the dimmed list under the glass sidebar), `Search Files` field "may be clipped" and Dynamic Type of the Drive places, contrast of the Drive places, the selected row preview. They need a look against screenshots before they go in the `reviewed` list; nothing was added to it. |
| `testAccessibilityAuditOfKeyScreensAtLargestDynamicType`, `testGermanKeyScreensAtLargestDynamicType` | "the unlock sheet did not appear": the Administration tab is reached, the unlock sheet is not found at the largest text size on the iPad (not looked at). |

### Restored composer windows

The composer is a window on the iPad (plans/02 I5.1). The system keeps the scene session of a window after the app ends
and restores it at the next launch, in front of the main window. In `-uiTesting` builds `ComposeWindowRoot` now closes a
restored composer: it brings a main window forward first (at a launch only the front scene is connected, closing it alone
ends the app, which is what the earlier attempt hit) and then destroys its own scene session. By hand this works: after
a launch with an old composer the main window shows within a second or two and the old composer is gone. In the suite
the old window is still found next to a new one in three tests, so the cleanup is not proven there; the cause is not
found. Not tried: a fresh process per test that wipes `UIApplication` scene sessions through the simulator, or opening the
composer on the iPad as a sheet in `-uiTesting`.

Closing a composer window also left the app on the Home Screen in the simulator (the main scene was in the background).
`ComposeWindowRoot.close()` now activates another window before it closes the composer; check this on a device.

### Product changes found on the iPad

- The conversation hid the tab bar on every size (written for the iPhone). The iPad keeps its bar at the top now; the
  iPhone is unchanged (`ConversationView`, size class).
- Toasts sit in the safe area of each tab and no longer at a fixed 96 pt (`ToastOverlay`, per tab content).
- Reduce Motion: the toast, the new-mail pill, the card and detail expansions, the snooze date picker, the Cc/Bcc fold and
  the edit mode use a cross-fade or no animation when the setting is on.
- With All Inboxes opened at launch, the notification explanation (plans/02 I7.3) appears on the iPad right after the
  first launch and not after a tap on a mailbox.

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

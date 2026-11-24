# iOS device matrix (plans/02 I11.1)

Run of 24.11.2026 on the simulators of Xcode with iOS 27.2: iPhone 17e and iPad Pro 11-inch (M5), each a private
device, portrait. Language and region are fixed to English by the scheme.

## iPhone 17e

| Suite | Result |
| --- | --- |
| Unit tests (`TarleMail-iOS-Tests`, Swift Testing) | 86 tests in 20 suites passed |
| UI tests (`TarleMail-iOS-UITests`) | 52 tests, 0 failures (includes the 5 new ones for links and shortcuts) |

## iPad Pro 11-inch (M5)

The UI suite was written for the iPhone. A first run of the mail-flow subset (16 tests) on one iPad simulator without
resetting it between tests gave 5 passes and 11 failures. Run each on its own on a freshly erased simulator, the tests
that matter for the new work pass:

| Test | Result on a clean iPad |
| --- | --- |
| `testCommandNOpensTheComposer` (⌘N, hardware keyboard) | passed |
| `testCommandRRepliesToTheOpenMessage` (⌘R) | passed |
| `testComposeLinkOpensComposerWithRecipientSubjectAndBody` (`tarlemail://compose?...`) | passed |
| `testDriveLinkOpensTheFolderFromColdStart` (`tarlemail://drive/item/<folder>`) | passed |
| `testDriveLinkToAFileOpensItsFolder` (`tarlemail://drive/item/<file>`) | passed |
| `testDeepLinkOpensMessageFromColdStart`, `testMailtoLinkOpensComposer` | passed in the first run |

### What failed on the iPad and why (not fixed)

Failed in the first run: `testMailboxListShowsSharedMailboxBadge`, `testOpenMessageRendersReader`,
`testContextMenuArchiveIsTheVisibleAlternativeToTheSwipe`, `testSwipeArchiveRemovesRow`, `testComposeSendAndUndo`,
`testReplyFromConversation`, `testEditModeMovesMessageToFolder`, `testSearchWithTokenFiltersUnread`,
`testDriveTabBrowsesFolders`, plus the new tests that followed a composer. Two causes:

1. **Test assumptions of the iPhone.** On the iPad in portrait the Mail tab opens on "No mailbox selected" with the
   sidebar collapsed (`ipad-launch-portrait.png`), so `mailbox-favorite:inboxes` is not on screen, and the tab bar is the
   floating bar at the top, which `app.tabBars` does not return (`openDrive` looks for it). These tests need an iPad
   variant of their helpers (open the sidebar first, find the tabs through the top bar). Not small, left as is.
2. **The composer is a window on the iPad** (plans/02 I5.1). The system keeps the scene session of a composer after the
   app is terminated and restores it at the next launch, in front of the main window ("1 hidden window"). A test that
   opens a composer therefore taints the following tests in the same simulator: they see the old composer
   (`composer-subject` = "Re: Kernel patch review" or empty). A reset of the simulator between tests removes it; the
   five tests above were run that way. Destroying the scene sessions at launch (tried in `AppDelegate`) ends the app
   when the main scene goes with them; `-ApplePersistenceIgnoreState` made it worse. Neither is in the code.

Product observation for the iPad: with no stored selection the Mail tab opens on two empty columns in portrait. Selecting
All Inboxes by default would make the iPad start like the iPhone's list. Not changed here.

Screenshot: `screenshots/ipad-launch-portrait.png` (fresh iPad launch, signed in to the fake account).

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

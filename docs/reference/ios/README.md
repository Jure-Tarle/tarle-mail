# iOS and iPadOS: screen map and HIG review (plans/02 I0.3)

Review of the implemented iOS app against the Apple Human Interface Guidelines (navigation, tab bar, sheets, swipe actions, Dynamic Type, Liquid Glass, motion). Date: 24.11.2026, branch `agent/2026-11-22-native-apps` at `c747842`.

## Method and limits

- Read the code of `apps/iOS/TarleMail` and the audit notes in `docs/qa/ios/accessibility.md` and `docs/qa/ios/localization.md`. Every deviation below has a `file:line` reference (lines of `c747842`).
- **Not done:** the `apple-hig-skill` named in `AGENTS.md` was not available in this session, so the review is against the HIG as read by the reviewer, not a skill run. No screenshots were taken, nothing was run on a device, and the Liquid Glass look under iOS 27 was not looked at. Findings about the look are therefore from code (which controls are system controls) and need an eye on a device or simulator.
- Paths below are relative to `apps/iOS/TarleMail/`.

## Screen map (replaces the wireframes of I0.3)

The implementation is the wireframe; this is its structure. The plan's wireframes were not drawn before the code, and no screenshots exist yet in the repo.

```text
TabView (.sidebarAdaptable)            iPhone: tab bar        iPad: collapsible sidebar
  Mail            NavigationStack: Mailboxes -> Message list -> Conversation
                  iPad: NavigationSplitView, three columns
  Drive           (only with Drive scope)   places -> folder (list or grid) -> Quick Look; transfers sheet
  Contacts        (only with contacts scope) list -> detail; editor sheet
  Administration  (only for admins with a device key) unlock -> Users | Mailboxes | Domains | Routing | System
  Search          Tab(role: .search): tokens, scope "All / This Mailbox", suggestions, results -> Conversation
Sheets:  Settings (account button, "Done"), Composer (.large, iPad: own window), Snooze, Follow-up, Move,
         Notes, Sender info, Folder management, Send Later, Templates, Notification explanation
Full screen: Onboarding (add account), Camera and document scanner in the composer, Quick Look
```

Entry points: mailbox list has the account button (top left, opens Settings), "Edit" (top right, folder management), and on iPhone a floating "New Message" button above the tab bar. The conversation hides the tab bar and shows a bottom bar (Archive, Delete, Reply, More) and Previous/Next at the top.

## What follows the HIG

| Area | Evidence |
| --- | --- |
| Tab bar and sidebar | `TabView` with `.tabViewStyle(.sidebarAdaptable)`, Search as `Tab(role: .search)`, at most five tabs on the iPhone, tabs that the account cannot use are removed instead of disabled (`Shell/MainTabView.swift:24-52`). |
| Navigation | `NavigationStack` on the iPhone, three-column `NavigationSplitView` on the iPad, both driven by one router, so deep links and restored state work on either (`Shell/MailTab.swift:29-74`). The tab bar is hidden where a bottom bar replaces it, as in Mail (`Reader/ConversationView.swift:34`, `Mail/List/MessageListView.swift:42`). |
| Sheets | Cancel on the left, confirm on the right (`.cancellationAction`, `.confirmationAction`), detents fitting the content (`.medium` for the follow-up sheet `Mail/Extras/FollowUps.swift:178`, `.medium/.large` for Snooze, Move, Sender info). Dismissing the composer by swipe asks "Save this draft?" instead of discarding (`Compose/PresentationHook.swift`, `Compose/ComposerView.swift:127`). |
| Destructive actions | Confirmation dialogs name the consequence: permanent delete (`Mail/List/MessageRowActions.swift:113`), delete conversation (`Reader/ConversationView.swift:43`), block or delete a contact (`Contacts/ContactsTab.swift:259`, `:265`). Moving to the trash needs no dialog; batch actions return an undo (`Mail/Actions/BatchAction.swift:7`, `:70`). |
| Swipe actions | Leading and trailing swipes with `allowsFullSwipe`, configurable in Settings, colours with icons and labels, an action the right does not allow is left out; the same actions are in the context menu (with a preview) and in `accessibilityActions`, so VoiceOver and Voice Control do not depend on the swipe (`Mail/List/MessageRowActions.swift:89-112`). |
| Lists and search | Pull to refresh, edit mode with a bottom bar for batch actions, native `searchable` with tokens, scopes and suggestions (`Mail/Search/SearchTabView.swift:115-124`). |
| Dynamic Type | All text styles are semantic (`TMDesign/TMTypography.swift`: `Font.headline`, `.subheadline`, `.footnote`, …), no fixed point sizes in body text. At accessibility sizes the layouts stack and wrap (`Support/AccessibilityLayout.swift`, `Mail/List/MessageRowView.swift`, composer, conversation header); hit areas of at least 44 pt where the audit flagged smaller ones (`Reader/MessageCardView.swift:187`). The audit at AX5 passes for nine screens (`docs/qa/ios/accessibility.md`). |
| Colour and contrast | System backgrounds, semantic colours, accent from the asset catalog; secondary text uses a grey of at least 4.5:1 on all system backgrounds, tested in `TMDesignTests`. Status is never colour alone: the swipe and badge colours come with icons and text. |
| Feedback | `sensoryFeedback(.success)` on saved settings (`Settings/MailboxSettingsScreens.swift:138`, `:223`). |
| Privacy prompts | The notification permission dialog comes after the first inbox opens and an explanation sheet (`Notifications/NotificationPrompt.swift`), camera and Face ID have German and English usage texts. |
| Liquid Glass (system) | Bars, tab bar, sidebar, search and sheets are system components, so they get the iOS 27 material without code. There is no custom `glassEffect` anywhere in the app, which is correct where the system controls are used and a gap where custom floating controls exist (see the deviations). |

## Deviations

Severity: **Should** is a deviation from a HIG rule or from the platform's expected behaviour, **Could** is polish.

| # | Severity | Finding | Where | Suggested change |
| --- | --- | --- | --- | --- |
| 1 | Should | The floating "New Message" button is a hand-made opaque accent circle with a drop shadow. It is not a system control, does not use Liquid Glass, has a fixed 56 pt size, and sits in a bottom inset above the sync status line. The HIG puts the primary compose action in a toolbar (iOS 26 and later: a bottom bar item, which the system renders as glass). The plan chose this button on purpose (plans/02 section 2) because a bottom toolbar would sit under the tab bar. | `Compose/ComposeEntryPoints.swift:23-41`, inset `:46-61` | Use a glass button (`.buttonStyle(.glass)` or `glassEffect` in a `GlassEffectContainer`), or a `ToolbarItem(placement: .bottomBar)` in the list when the tab bar can minimise. Keep the 44 pt minimum and scale with `@ScaledMetric`. |
| 2 | ~~Should~~ fixed (24.11.2026) | Reduce Motion is read where the app animates by itself: the toast (cross-fade instead of the move), the new-mail pill, the card and detail expansions, the snooze date picker, the Cc/Bcc fold and the edit mode use a cross-fade or no animation when the setting is on. | `Support/ToastCenter.swift`, `Mail/List/MessageListView.swift`, `Reader/ConversationView.swift`, `Reader/MessageCardView.swift`, `Mail/Extras/SnoozeSheet.swift`, `Compose/ComposerView.swift` (`\.accessibilityReduceMotion`) | None. The setting itself is still tried by hand (`docs/qa/ios/accessibility.md`). |
| 3 | ~~Should~~ fixed for the position (24.11.2026) | The toast no longer sits at a fixed 96 pt: `ToastOverlay` is laid out inside the safe area of each tab's content, so the system adds the tab bar or bottom bar height (iPhone, iPad, landscape). It is still a custom `regularMaterial` capsule with a shadow, not a glass element. | `Support/ToastCenter.swift` (`ToastOverlay`), `Shell/MainTabView.swift:29-55` | Look at the glass treatment only if the toast is redesigned. |
| 4 | Should | Undo by shaking is wired to the toast's action. The toast also has a visible button (`perform`), so the shake is not the only way; but a shake is a system gesture for undo and is switched off by many people (Settings › Accessibility › Touch › Shake to Undo). | `Support/ToastCenter.swift:103-138`, `Shell/MainTabView.swift:78` | Keep it as an extra; make sure the button is always shown and spoken by VoiceOver. |
| 5 | Should | The mailbox list pushes a 400 ms sleep before it lets the stack take the path of a deep link, to work around the tab bar being hidden by the first build of the stack. It is a timing guess; a slow device can still show the tab bar over the reader (commit `dc1082a` fixed the case seen). | `Shell/MailTab.swift:12-14`, `:38` | Replace by a state that flips after the first layout pass, or push the path in `onAppear` of the stack's root. |
| 6 | Could | Status and banner strips use `.background(.bar)` in a bottom inset. With iOS 26 and later, the scroll edge effect of the system bars is the expected treatment; a hand-made bar looks like the old toolbar material and the audit reported unattributed contrast failures at exactly these places (`docs/qa/ios/accessibility.md`, "Open" 1). | `Offline/SyncStatusLine.swift:64`; `Mail/Mailboxes/OutboxBanner.swift:73`; `Drive/DriveFolderView.swift:496` | Check against the real glass; use `safeAreaBar` or `scrollEdgeEffectStyle` if available in the iOS 27 SDK. |
| 7 | Could | Two decorative icons use a fixed `.system(size: 56)` and do not scale with Dynamic Type. They are hidden from VoiceOver. | `Shell/RootView.swift:123`, `Notifications/NotificationPrompt.swift:60` | `@ScaledMetric` as in `Drive/DriveFolderView.swift:447`. |
| 8 | Could | The context-menu preview is a fixed 320 pt wide, ignoring the width of the device and the text size. | `Mail/List/MessageRowActions.swift:200` | Use a flexible width with a maximum. |
| 9 | Could | "Edit" in the mailbox list opens a folder management sheet, while "Select" in the message list toggles the system edit mode. Two meanings of edit in one flow. | `Mail/Mailboxes/MailboxListView.swift:41-44`, `Mail/List/MessageListView.swift:225-231` | Rename the first to "Folders" or use the system edit mode for reordering. |
| 10 | Could | Charts use a fixed palette of blue, green, orange and red. Series are told apart by colour; the legend carries names, but colour-blind readers get no second cue. | `Admin/SystemScreens.swift:256` | Add symbols or dash styles per series. |
| 11 | Could | The settings sheet is opened from an "account" button; the plan's choice. Common in Mail apps but an iPad user may expect Settings in the sidebar. | `Shell/MainTabView.swift:53`, `Mail/Mailboxes/MailboxListView.swift:33-40` | None needed; check on the iPad. |

## Open for a device or simulator look

- Liquid Glass rendering of the tab bar, the minimised tab bar on scroll, and sheet backgrounds at iOS 27; contrast of the status line over a glass bar.
- iPad: the conversation keeps the tab bar at the top on the iPad and hides it on the iPhone only (size class, `Reader/ConversationView.swift`); Stage Manager is not looked at.
- iPad keyboard shortcuts: `MailCommands` publishes them (`docs/qa/ios/device-matrix.md`); the ⌘-hold overlay and the menu bar are still to be checked on a device with a keyboard.
- Landscape on the smallest and largest iPhone, Split View and Slide Over (plans/02 I11.1).
- VoiceOver reading order and rotor actions (listed as manual in `docs/qa/ios/accessibility.md`).

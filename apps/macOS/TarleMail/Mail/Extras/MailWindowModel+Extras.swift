import Foundation
import TMFeatures
import TMModel
import TMServerAPI

/// Whether a Tarle Mail extra can run now, and if not, the sentence for the tooltip of its disabled button.
enum ExtraAvailability: Equatable {
    case enabled
    case disabled(String)

    var isEnabled: Bool { self == .enabled }

    var reason: String? {
        if case .disabled(let reason) = self { reason } else { nil }
    }
}

/// Snooze and follow-ups of the main window (plans/01 M6.1, M6.2). The calls are the shared runners; the window only
/// decides what is selected, says what happened and refreshes the lists.
extension MailWindowModel {
    // MARK: Notice

    func show(_ notice: WindowNotice) {
        noticeTask?.cancel()
        self.notice = notice
        let id = notice.id
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, self?.notice?.id == id else { return }
            self?.notice = nil
        }
    }

    func dismissNotice() {
        noticeTask?.cancel()
        notice = nil
    }

    // MARK: Snooze

    var isSnoozedList: Bool { selection == .snoozed && drivePlace == nil && contacts == nil && !isSearching }

    private var needsExtras: String {
        String(localized: "This needs a sign-in with the extras permission.")
    }

    func snoozeAvailability(ids: Set<String>? = nil) -> ExtraAvailability {
        guard session?.features.extras == true else { return .disabled(needsExtras) }
        guard list != nil, !isSearching, drivePlace == nil, contacts == nil, !isSnoozedList else {
            return .disabled(ActionPresentation.explanation(of: .notAvailableHere))
        }
        let rows = rows(of: ids)
        guard !rows.isEmpty else { return .disabled(ActionPresentation.explanation(of: .nothingSelected)) }
        if let denied = rows.first(where: { $0.isServerBacked || !$0.capabilities.canMove }) {
            return .disabled(ActionPresentation.explanation(of: denied.isServerBacked ? .notAvailableHere : .noPermission(denied.capabilities.permission)))
        }
        return .enabled
    }

    func unsnoozeAvailability(ids: Set<String>? = nil) -> ExtraAvailability {
        guard session?.features.extras == true else { return .disabled(needsExtras) }
        guard isSnoozedList, !rows(of: ids).isEmpty else {
            return .disabled(isSnoozedList ? ActionPresentation.explanation(of: .nothingSelected) : String(localized: "Only messages in Snoozed can be brought back."))
        }
        return .enabled
    }

    /// Hides the messages until `date`; the notice offers to take it back.
    func snooze(until date: Date, ids: Set<String>? = nil) {
        guard let session, snoozeAvailability(ids: ids).isEnabled else { return }
        let targets = rows(of: ids).map(\.id)
        Task { [weak self] in
            if let failure = await SnoozeRunner.snooze(targets, until: date, session: session) {
                self?.show(.failure(failure.message))
                return
            }
            self?.show(WindowNotice(
                message: String(localized: "Snoozed until \(date.formatted(date: .abbreviated, time: .shortened))"),
                undo: { [weak self] in
                    Task {
                        await SnoozeRunner.undoSnooze(targets, session: session)
                        await self?.refreshAfterSnooze()
                    }
                }))
            await self?.refreshAfterSnooze()
        }
    }

    func beginPickingSnoozeDate(ids: Set<String>? = nil) {
        snoozeTargetIDs = ids
        isPickingSnoozeDate = true
    }

    /// Brings the messages of the Snoozed list back to the inbox.
    func unsnooze(ids: Set<String>? = nil) {
        guard let session, unsnoozeAvailability(ids: ids).isEnabled else { return }
        let targets = rows(of: ids).map(\.id)
        Task {
            if let failure = await SnoozeRunner.unsnooze(targets, session: session) {
                show(.failure(failure.message))
                return
            }
            show(WindowNotice(message: String(localized: "Back in your inbox")))
            await refreshAfterSnooze()
        }
    }

    private func refreshAfterSnooze() async {
        _ = await session?.refresh()
        await mailboxes?.refresh()
        if isSnoozedList { await list?.reload() }
    }

    // MARK: Follow-ups

    /// Whether the message that is open is one of the user's own sent messages: only those can wait for a reply.
    var openMessageIsSent: Bool {
        guard let detail = reader?.detail, detail.summary.id == openEmailID else { return false }
        return detail.summary.mailboxIds.contains { id in
            if case .role(_, .sent)? = MailboxRef(encoded: id) { true } else { false }
        }
    }

    func followUpAvailability() -> ExtraAvailability {
        guard session?.features.extras == true else { return .disabled(needsExtras) }
        guard openEmailID != nil else { return .disabled(ActionPresentation.explanation(of: .nothingSelected)) }
        guard openMessageIsSent else { return .disabled(String(localized: "Reminders work on messages you sent.")) }
        return .enabled
    }

    /// Arms "remind me if nobody replies" on the open sent message.
    func remind(_ choice: FollowUpChoice) {
        guard let session, followUpAvailability().isEnabled, let id = openEmailID else { return }
        Task {
            if let failure = await choice.arm(messageID: id, session: session) {
                show(.failure(failure.message))
            } else {
                show(WindowNotice(message: String(localized: "Reminder set")))
            }
        }
    }

    /// Loads the due reminders when All Inboxes is open.
    func loadFollowUps() async {
        guard selection == .allInboxes, session?.features.extras == true else { return }
        await followUps?.load()
    }

    func dismiss(_ item: DueFollowUp) {
        guard let followUps else { return }
        Task {
            if let failure = await followUps.dismiss(item) { show(.failure(failure.message)) }
        }
    }

    func remindAgain(_ item: DueFollowUp, days: Int) {
        guard let followUps else { return }
        Task {
            if let failure = await followUps.snooze(item, days: days) {
                show(.failure(failure.message))
            } else {
                show(WindowNotice(message: String(localized: "Reminder set")))
            }
        }
    }
}

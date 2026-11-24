import SwiftUI
import TMDesign
import TMFeatures

/// What happens to the message after Send: the undo banner during the delay, the failure with Try Again, the confirmation
/// (plans/01 M5.4). The composer window and the quick reply show the same bar.
struct SendStatusBar: View {
    let model: ComposerModel
    /// The composer window asks about a conflict in an alert of its own; the quick reply has none and shows the choice here.
    var showsConflict = true

    var body: some View {
        VStack(spacing: 0) {
            if showsConflict, let conflict = model.conflict {
                bar(symbol: "exclamationmark.triangle.fill", tint: TMColor.danger) {
                    Text("This draft was changed on another device at \(conflict.savedAt.formatted(date: .abbreviated, time: .shortened)).")
                } actions: {
                    Button("Keep This Version") { Task { await model.resolveConflict(.keepMine) } }
                        .accessibilityIdentifier("composer.conflict.keep")
                    Button("Load Other Version") { Task { await model.resolveConflict(.loadTheirs) } }
                        .accessibilityIdentifier("composer.conflict.load")
                }
                .accessibilityIdentifier("composer.conflictBanner")
            }
            status
        }
    }

    @ViewBuilder
    private var status: some View {
        switch model.sendState {
        case .editing:
            if model.isPreparingDriveLinks {
                bar(symbol: "icloud.and.arrow.up", tint: TMColor.accent) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Uploading to Drive…")
                    }
                }
                .accessibilityIdentifier("composer.driveLinkBanner")
            } else if let failure = model.sendFailure {
                bar(symbol: "exclamationmark.triangle.fill", tint: TMColor.danger) {
                    Text(verbatim: failure == .forbidden
                        ? String(localized: "This sender is not allowed to send mail.") : failure.message)
                }
            }
        case .sending(_, let sendAfter):
            bar(symbol: "paperplane", tint: TMColor.accent) {
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    let seconds = Int(sendAfter.timeIntervalSince(context.date).rounded(.up))
                    if seconds > 0 { Text("Sending in \(seconds) s…") } else { Text("Sending…") }
                }
            } actions: {
                Button("Undo") { Task { await model.cancelSend() } }
                    .accessibilityIdentifier("composer.undoSend")
            }
            .accessibilityIdentifier("composer.sendingBanner")
        case .sent:
            bar(symbol: "checkmark.circle.fill", tint: .green) { Text("Message sent.") }
                .accessibilityIdentifier("composer.sentBanner")
        case .scheduled(let date):
            bar(symbol: "clock", tint: TMColor.accent) {
                Text("Scheduled for \(date.formatted(date: .abbreviated, time: .shortened)).")
            }
            .accessibilityIdentifier("composer.scheduledBanner")
        case .failed(let failure):
            bar(symbol: "exclamationmark.triangle.fill", tint: TMColor.danger) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("The message was not sent.").fontWeight(.semibold)
                    Text(verbatim: failure.message).foregroundStyle(TMColor.secondaryLabel)
                }
            } actions: {
                Button("Try Again") { Task { await model.retrySend() } }
                    .accessibilityIdentifier("composer.retrySend")
                Button("Discard") { Task { await model.discardFailedSend() } }
                    .accessibilityIdentifier("composer.discardSend")
            }
            .accessibilityIdentifier("composer.failedBanner")
        }
    }

    private func bar<Message: View, Actions: View>(
        symbol: String, tint: Color, @ViewBuilder message: () -> Message, @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            message()
                .font(.callout)
            Spacer(minLength: 8)
            actions()
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .contain)
    }
}

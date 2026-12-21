import SwiftUI
import TMDesign
import TMModel

/// A large row: avatar, sender, subject, a two-line preview, time and indicators.
struct MessageRowView: View {
    let email: EmailSummary
    /// Sent and Drafts show who the message went to instead of who sent it.
    var showsRecipient = false
    /// Messages in the conversation of a grouped list row; 1 shows no count.
    var threadCount = 1
    /// A small chevron after the time, as Mail shows it, for rows that open the message.
    var showsChevron = false
    @Environment(LocalPreferences.self) private var preferences
    @Environment(\.dynamicTypeSize) private var typeSize

    /// At accessibility sizes the avatar and the time give way: every text gets the full width and may wrap.
    private var isLarge: Bool { typeSize.isAccessibilitySize }

    private var isUnread: Bool { email.isUnread }
    private var isFlagged: Bool { email.isFlagged }
    private var person: EmailAddress? { (showsRecipient ? email.to.first : email.from.first) }
    private var personName: String {
        let name = person?.name?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? (person?.email ?? String(localized: "Unknown sender")) : name
    }
    private var subject: String {
        let text = email.subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? String(localized: "(No subject)") : text
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if !isLarge {
                ZStack(alignment: .topLeading) {
                    AvatarView(name: person?.name, email: person?.email ?? "", size: 44)
                    if isUnread {
                        Circle()
                            .fill(TMColor.accent)
                            .frame(width: 12, height: 12)
                            .overlay(Circle().stroke(TMColor.background, lineWidth: 2))
                            .offset(x: -4, y: -4)
                    }
                }
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                header
                Text(verbatim: subject)
                    .font(TMTypography.subject)
                    .fontWeight(isUnread ? .semibold : .regular)
                    .lineLimit(isLarge ? 3 : 1)
                HStack(alignment: .top, spacing: 6) {
                    if preferences.previewLines > 0 {
                        Text(verbatim: email.preview)
                            .font(TMTypography.preview)
                            .foregroundStyle(.tmSecondary)
                            .lineLimit(preferences.previewLines)
                    }
                    Spacer(minLength: 0)
                    if email.hasAttachment {
                        Image(systemName: "paperclip")
                            .foregroundStyle(.tmSecondary)
                    }
                    if isFlagged {
                        Image(systemName: "flag.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var header: some View {
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        return layout {
            HStack(spacing: 6) {
                if isLarge && isUnread {
                    Circle().fill(TMColor.accent).frame(width: 12, height: 12)
                }
                Text(verbatim: personName)
                    .font(TMTypography.sender)
                    .fontWeight(isUnread ? .bold : .regular)
                    .lineLimit(isLarge ? 3 : 1)
            }
            if !isLarge { Spacer(minLength: 4) }
            HStack(spacing: 6) {
                if threadCount > 1 { countBadge }
                Text(verbatim: email.receivedAt.rowTimestamp)
                    .font(TMTypography.timestamp)
                    .foregroundStyle(.tmSecondary)
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private var countBadge: some View {
        Text(verbatim: String(threadCount))
            .font(.caption2.monospacedDigit().weight(.medium))
            .foregroundStyle(.tmSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(TMColor.secondaryBackground, in: Capsule())
            .accessibilityHidden(true)
    }

    private var accessibilityText: String {
        var parts: [String] = []
        if isUnread { parts.append(String(localized: "Unread")) }
        if isFlagged { parts.append(String(localized: "Flagged")) }
        parts.append(personName)
        parts.append(subject)
        if threadCount > 1 { parts.append(String(localized: "\(threadCount) messages in the conversation")) }
        if email.hasAttachment { parts.append(String(localized: "Has attachment")) }
        parts.append(email.receivedAt.rowTimestamp)
        if preferences.previewLines > 0 { parts.append(email.preview) }
        return parts.joined(separator: ", ")
    }
}

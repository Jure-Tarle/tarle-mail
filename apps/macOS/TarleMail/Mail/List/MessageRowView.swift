import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// One row of the message list: avatar, sender (the recipient in Sent), subject, preview, relative date, and the
/// unread, flag and attachment indicators.
struct MessageRowView: View {
    let row: MessageRow
    let showsRecipient: Bool
    let previewLines: Int

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            unreadDot
            AvatarView(name: counterpart?.name, email: counterpart?.email ?? "", size: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: counterpartTitle)
                        .font(TMTypography.sender.weight(row.isUnread ? .semibold : .regular))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    indicators
                    Text(verbatim: RelativeDate.text(for: row.email.receivedAt))
                        .font(TMTypography.timestamp)
                        .foregroundStyle(TMColor.secondaryLabel)
                }
                Text(verbatim: subject)
                    .font(TMTypography.subject.weight(row.isUnread ? .semibold : .regular))
                    .lineLimit(1)
                if previewLines > 0, !row.email.preview.isEmpty {
                    Text(verbatim: row.email.preview)
                        .font(TMTypography.preview)
                        .foregroundStyle(TMColor.secondaryLabel)
                        .lineLimit(previewLines)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("message.\(row.id)")
    }

    private var unreadDot: some View {
        Circle()
            .fill(row.isUnread ? TMColor.accent : Color.clear)
            .frame(width: 8, height: 8)
            .padding(.top, 12)
            .accessibilityHidden(true)
    }

    private var indicators: some View {
        HStack(spacing: 4) {
            if row.isFlagged {
                Image(systemName: "flag.fill").foregroundStyle(TMColor.warning)
            }
            if row.email.hasAttachment {
                Image(systemName: "paperclip").foregroundStyle(TMColor.secondaryLabel)
            }
        }
        .imageScale(.small)
        .accessibilityHidden(true)
    }

    private var counterpart: EmailAddress? {
        (showsRecipient ? row.email.to.first : row.email.from.first) ?? row.email.from.first
    }

    private var counterpartTitle: String {
        guard let counterpart else { return String(localized: "Unknown sender") }
        let name = counterpart.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? counterpart.email : name
    }

    private var subject: String {
        let text = row.email.subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? String(localized: "(No subject)") : text
    }

    private var accessibilityLabel: String {
        var parts: [String] = []
        if row.isUnread { parts.append(String(localized: "Unread")) }
        if row.isFlagged { parts.append(String(localized: "Flagged")) }
        parts.append(counterpartTitle)
        parts.append(subject)
        if row.email.hasAttachment { parts.append(String(localized: "Has attachment")) }
        parts.append(RelativeDate.text(for: row.email.receivedAt))
        return parts.joined(separator: ", ")
    }
}

/// "14:05" today, "Yesterday", the weekday within a week, the date after that.
enum RelativeDate {
    static func text(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            let formatter = RelativeDateTimeFormatter()
            formatter.dateTimeStyle = .named
            return formatter.localizedString(from: DateComponents(day: -1)).localizedCapitalized
        }
        if let week = calendar.date(byAdding: .day, value: -6, to: now), date > week {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(date: .numeric, time: .omitted)
    }
}

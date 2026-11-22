import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// To, Cc or Bcc: the recipients as removable tokens, a text field for the next one, and contact suggestions
/// (plans/01 M5.1). A comma, semicolon, Return or leaving the field turns the typed text into a token; text that is
/// no address becomes a red token that blocks sending.
struct RecipientFieldView: View {
    let title: LocalizedStringKey
    let field: RecipientField
    let model: ComposerModel
    let identifier: String
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    private var recipients: [Recipient] {
        switch field {
        case .to: model.to
        case .cc: model.cc
        case .bcc: model.bcc
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .foregroundStyle(TMColor.secondaryLabel)
                .frame(width: 52, alignment: .trailing)
            FlowLayout(spacing: 4) {
                ForEach(recipients) { recipient in
                    RecipientToken(recipient: recipient) { model.removeRecipient(recipient.id, from: field) }
                }
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 140)
                    .focused($isFocused)
                    .onSubmit(commit)
                    .onChange(of: draft) { _, text in
                        if text.hasSuffix(",") || text.hasSuffix(";") {
                            draft = String(text.dropLast())
                            commit()
                        } else {
                            model.updateContactQuery(text)
                        }
                    }
                    .onChange(of: isFocused) { _, focused in
                        if !focused { commit() }
                    }
                    .accessibilityLabel(Text(title))
                    .accessibilityIdentifier(identifier)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .bottomLeading) { suggestions }
        .zIndex(isFocused ? 1 : 0)
    }

    private func commit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        model.updateContactQuery("")
        guard !text.isEmpty else { return }
        model.addRecipients(text, to: field)
    }

    @ViewBuilder
    private var suggestions: some View {
        if isFocused, !draft.isEmpty, !model.contactSuggestions.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.contactSuggestions) { suggestion in
                    Button {
                        draft = ""
                        model.updateContactQuery("")
                        model.addRecipients(suggestion.address.formatted, to: field)
                    } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: suggestion.address.displayName)
                            if suggestion.address.displayName != suggestion.address.email {
                                Text(verbatim: suggestion.address.email)
                                    .font(.caption)
                                    .foregroundStyle(TMColor.secondaryLabel)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("composer.suggestion.\(suggestion.id)")
                }
            }
            .frame(width: 320)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(TMColor.separator))
            .shadow(radius: 6, y: 2)
            .offset(x: 60, y: 8 + CGFloat(model.contactSuggestions.count) * 36)
            .accessibilityIdentifier("composer.suggestions")
        }
    }
}

private struct RecipientToken: View {
    let recipient: Recipient
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            if !recipient.isValid {
                Image(systemName: "exclamationmark.triangle.fill").imageScale(.small)
            }
            Text(verbatim: recipient.isValid ? recipient.address.displayName : recipient.address.email)
                .lineLimit(1)
            Button(action: remove) {
                Image(systemName: "xmark")
                    .imageScale(.small)
                    .fontWeight(.semibold)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Remove \(recipient.address.email)"))
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .foregroundStyle(recipient.isValid ? Color.primary : TMColor.danger)
        .background(
            (recipient.isValid ? TMColor.accent.opacity(0.14) : TMColor.danger.opacity(0.14)), in: Capsule())
        .help(recipient.isValid ? recipient.address.email : String(localized: "This is not a valid address."))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("composer.token.\(recipient.id)")
    }
}

/// Lays its children out in rows and wraps to the next row when the width is used up.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(width: bounds.width, subviews: subviews)
        for (index, frame) in arrangement.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            usedWidth = max(usedWidth, x - spacing)
        }
        return (CGSize(width: usedWidth, height: y + rowHeight), frames)
    }
}

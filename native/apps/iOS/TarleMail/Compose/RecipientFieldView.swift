import SwiftUI
import TMDesign
import TMFeatures
import TMModel

/// One address row of the composer: tokens for the addresses, a text field for the next one, and contact
/// suggestions below while the field has the focus. A comma, semicolon, Return or leaving the field turns the text into
/// a token; text that is no address becomes a red token that blocks sending until it is removed.
struct RecipientFieldView: View {
    let title: LocalizedStringKey
    let field: RecipientField
    let model: ComposerModel
    let identifier: String
    @State private var text = ""
    @FocusState private var isFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var recipients: [Recipient] {
        switch field {
        case .to: model.to
        case .cc: model.cc
        case .bcc: model.bcc
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The title sits above the addresses at accessibility sizes; beside them it would leave no room for them.
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                Text(title)
                    .font(TMTypography.body)
                    .foregroundStyle(TMColor.secondaryLabel)
                    .frame(minWidth: 36, alignment: .leading)
                FlowLayout(spacing: 6) {
                    ForEach(recipients) { recipient in
                        chip(recipient)
                    }
                    TextField("", text: $text)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($isFocused)
                        .frame(minWidth: 120)
                        .onSubmit { commit() }
                        .accessibilityLabel(title)
                        .accessibilityIdentifier(identifier)
                }
            }
            .padding(.vertical, 8)
            if isFocused, !model.contactSuggestions.isEmpty, !text.isEmpty {
                suggestions
            }
        }
        .onChange(of: text) { _, value in
            if let last = value.last, last == "," || last == ";" || last == "\n" {
                commit()
            } else {
                model.updateContactQuery(value)
            }
        }
        .onChange(of: isFocused) { _, focused in
            if !focused { commit() }
        }
    }

    private func chip(_ recipient: Recipient) -> some View {
        Button {
            model.removeRecipient(recipient.id, from: field)
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: recipient.address.name?.isEmpty == false ? (recipient.address.name ?? "") : recipient.address.email)
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
            }
            .font(TMTypography.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(recipient.isValid ? TMColor.primaryLabel : TMColor.danger)
            .background(
                (recipient.isValid ? TMColor.accent.opacity(0.14) : TMColor.danger.opacity(0.14)), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recipient.isValid ? "\(recipient.address.email)" : "\(recipient.address.email), not a valid address")
        .accessibilityHint("Removes this recipient")
        .accessibilityIdentifier("\(identifier)-chip-\(recipient.id)")
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.contactSuggestions) { suggestion in
                Button {
                    model.addRecipients(suggestion.address.email, to: field)
                    text = ""
                    model.updateContactQuery("")
                } label: {
                    VStack(alignment: .leading) {
                        if let name = suggestion.address.name, !name.isEmpty {
                            Text(verbatim: name).font(TMTypography.body)
                        }
                        Text(verbatim: suggestion.address.email)
                            .font(TMTypography.secondary)
                            .foregroundStyle(TMColor.secondaryLabel)
                    }
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("suggestion-\(suggestion.id)")
                Divider()
            }
        }
        .padding(.leading, 44)
    }

    private func commit() {
        let value = text.trimmingCharacters(in: CharacterSet(charactersIn: ",; \n"))
        text = ""
        guard !value.isEmpty else { return }
        model.addRecipients(value, to: field)
        model.updateContactQuery("")
    }
}

/// Lays its children out in rows and starts a new row when one does not fit.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(in: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(in: bounds.width, subviews: subviews)
        for (index, origin) in result.origins.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(in width: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + rowHeight), origins)
    }
}

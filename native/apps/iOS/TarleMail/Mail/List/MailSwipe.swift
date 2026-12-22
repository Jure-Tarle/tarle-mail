import SwiftUI
import UIKit
import TMDesign

/// The action one side of a row's swipe runs.
struct MailSwipeAction {
    /// The short word under the icon.
    let title: LocalizedStringKey
    /// The full title, for VoiceOver.
    let accessibilityLabel: Text
    let systemImage: String
    let tint: Color
    let identifier: String
    /// The row leaves the list when the action runs (delete, archive, spam): a full swipe slides it out first.
    let removesRow: Bool
    let perform: () -> Void
}

/// A swipe drawn like Apple Mail's: a full-height color field behind the row, edge to edge, with a white icon and a
/// short word. A short swipe leaves the row open on the action's button; past half the row the icon jumps to the
/// row's edge with a tap of haptics, and letting go runs the action. The system's swipe actions draw a glass bubble
/// that stretches on a long swipe and cannot be styled, so the row draws its own.
struct MailSwipeModifier: ViewModifier {
    let leading: MailSwipeAction?
    let trailing: MailSwipeAction?

    @Environment(\.editMode) private var editMode
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var offset: CGFloat = 0
    @State private var dragStart: CGFloat?
    @State private var width: CGFloat = 0
    @State private var isPastCommit = false

    static let buttonWidth: CGFloat = 80
    private static let settle = Animation.spring(duration: 0.35, bounce: 0)

    /// The row's own margins: the row is laid out edge to edge so the color field reaches both screen edges.
    private var margin: CGFloat { sizeClass == .regular ? 20 : 16 }
    private var commitDistance: CGFloat { max(width * 0.5, Self.buttonWidth * 2) }
    /// Also on a row without actions (a read-only mailbox): the pan takes the sideways drag, which the list would
    /// otherwise count as a tap that opens the message.
    private var isEnabled: Bool { !(editMode?.wrappedValue.isEditing ?? false) }

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, margin)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Opaque only while moved, so the list's selection highlight still shows on a resting row.
            .background(offset == 0 ? Color.clear : TMColor.background)
            .overlay {
                // While open, a tap on the row closes it instead of opening the message.
                if offset != 0, dragStart == nil {
                    Color.clear.contentShape(Rectangle()).onTapGesture(perform: close)
                }
            }
            .offset(x: offset)
            .background { field }
            .clipped()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .gesture(HorizontalPan(isEnabled: isEnabled, onChange: changed, onEnd: ended))
            .sensoryFeedback(.impact(weight: .medium), trigger: isPastCommit) { _, isPast in isPast }
            .listRowInsets(EdgeInsets())
            .onChange(of: isEnabled) { _, enabled in if !enabled { offset = 0 } }
    }

    // MARK: Drawing

    @ViewBuilder
    private var field: some View {
        if offset > 0, let leading {
            side(leading, alignment: .leading, direction: 1)
        } else if offset < 0, let trailing {
            side(trailing, alignment: .trailing, direction: -1)
        }
    }

    private func side(_ action: MailSwipeAction, alignment: Alignment, direction: CGFloat) -> some View {
        ZStack(alignment: alignment) {
            action.tint
            Button { commit(action, direction: direction) } label: {
                VStack(spacing: 4) {
                    Image(systemName: action.systemImage)
                        .font(.system(size: 20, weight: .semibold))
                    Text(action.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(.white)
                .frame(width: Self.buttonWidth)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(action.accessibilityLabel)
            .accessibilityIdentifier("swipe-\(action.identifier)")
            .offset(x: direction * iconTravel)
            .animation(Self.settle, value: isPastCommit)
        }
    }

    /// How far the icon sits in from the outer edge: centered in the uncovered strip while it is narrower than a
    /// button, at the outer edge after that, and riding along the row's edge once a release would run the action.
    private var iconTravel: CGFloat {
        let revealed = abs(offset)
        if isPastCommit { return revealed - Self.buttonWidth }
        if revealed < Self.buttonWidth { return revealed / 2 - Self.buttonWidth / 2 }
        return 0
    }

    // MARK: Gesture

    private func changed(_ translation: CGFloat) {
        if dragStart == nil { dragStart = offset }
        var next = (dragStart ?? 0) + translation
        if next > 0, leading == nil { next = 0 }
        if next < 0, trailing == nil { next = 0 }
        offset = min(max(next, -width), width)
        isPastCommit = abs(offset) > commitDistance
    }

    private func ended(_ translation: CGFloat, velocity: CGFloat) {
        dragStart = nil
        let direction: CGFloat = offset > 0 ? 1 : -1
        guard let action = offset > 0 ? leading : offset < 0 ? trailing : nil else { return close() }
        if isPastCommit {
            commit(action, direction: direction)
        } else if abs(offset) > Self.buttonWidth * 0.6 || (abs(offset) > 24 && velocity * direction > 300) {
            withAnimation(Self.settle) { offset = direction * Self.buttonWidth }
        } else {
            close()
        }
    }

    private func close() {
        isPastCommit = false
        withAnimation(Self.settle) { offset = 0 }
    }

    private func commit(_ action: MailSwipeAction, direction: CGFloat) {
        isPastCommit = false
        guard action.removesRow else {
            withAnimation(Self.settle) { offset = 0 }
            action.perform()
            return
        }
        withAnimation(.easeIn(duration: 0.2)) {
            offset = direction * max(width, Self.buttonWidth)
        } completion: {
            action.perform()
            // The row normally leaves the list now; if it stays (a confirmation, a refusal), it slides back.
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                withAnimation(Self.settle) { offset = 0 }
            }
        }
    }
}

/// A pan that only starts on a mostly horizontal movement, so the list keeps scrolling vertically, and that leaves
/// the left screen edge to the system's back swipe.
private struct HorizontalPan: UIGestureRecognizerRepresentable {
    var isEnabled: Bool
    var onChange: (CGFloat) -> Void
    var onEnd: (CGFloat, CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began, .changed: onChange(translation)
        case .ended, .cancelled, .failed: onEnd(translation, recognizer.velocity(in: recognizer.view).x)
        default: break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let velocity = pan.velocity(in: view)
            guard abs(velocity.x) > abs(velocity.y) * 1.2 else { return false }
            if velocity.x > 0, let window = view.window, pan.location(in: window).x < 24 { return false }
            return true
        }
    }
}

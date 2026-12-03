import AppKit
import SwiftUI

extension View {
    /// Double-click the slider to set its default value.
    func resetOnDoubleClick(_ reset: @escaping () -> Void) -> some View {
        modifier(ClickAction(kind: .doubleClick, action: reset))
            .accessibilityAction(named: "Reset to Default", reset)
            .help("Double-click to reset to the default value.")
    }

    /// Right-click (or Control-click) the value to type a new one.
    /// `current` is the value in the units people read; `commit` gets the typed number in the same units.
    func typedValueEntry(_ title: String, hint: String, current: @escaping () -> Double,
                         commit: @escaping (Double) -> Void) -> some View {
        modifier(ValueEntry(title: title, hint: hint, current: current, commit: commit))
    }
}

/// Runs an action for one kind of click over the view.
/// SwiftUI tap gestures do not fire on AppKit sliders, because the slider tracks the mouse itself.
/// An event monitor sees the click before the slider gets it.
private struct ClickAction: ViewModifier {
    let kind: ClickCatcher.Kind
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.background {
            if isEnabled { ClickCatcher(kind: kind, action: action) }
        }
    }
}

struct ClickCatcher: NSViewRepresentable {
    enum Kind { case doubleClick, secondaryClick }
    let kind: Kind
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.kind = kind
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.kind = kind
        view.action = action
    }

    static func dismantleNSView(_ view: CatcherView, coordinator: ()) { view.stop() }

    final class CatcherView: NSView {
        var kind = Kind.doubleClick
        var action: () -> Void = {}
        private var monitor: Any?

        // The view only watches. Clicks go to the views in front of it.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, self.matches(event) else { return event }
                self.action()
                return nil  // The slider does not see this click, so it does not move the thumb.
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// True when the point is in this view and in every clipping ancestor, such as a scroll view.
        /// visibleRect is not reliable here: inside a SwiftUI scroll view it can be outside the view's own bounds.
        private func isShown(at windowPoint: NSPoint) -> Bool {
            var view: NSView? = self
            while let current = view {
                if current === self || current.clipsToBounds || current is NSClipView,
                   !current.convert(current.bounds, to: nil).contains(windowPoint) { return false }
                view = current.superview
            }
            return true
        }

        private func matches(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, !isHiddenOrHasHiddenAncestor else { return false }
            guard isShown(at: event.locationInWindow) else { return false }
            let control = event.modifierFlags.contains(.control)
            switch kind {
            case .doubleClick:
                return event.type == .leftMouseDown && event.clickCount == 2 && !control
            case .secondaryClick:
                return event.type == .rightMouseDown || (event.type == .leftMouseDown && control)
            }
        }
    }
}

private struct ValueEntry: ViewModifier {
    let title: String
    let hint: String
    let current: () -> Double
    let commit: (Double) -> Void
    @State private var open = false
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .modifier(ClickAction(kind: .secondaryClick, action: show))
            .accessibilityAction(named: "Enter Value", show)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                ValueField(title: title, hint: hint, text: $text) { typed in
                    guard let value = Self.parse(typed) else { return false }
                    commit(value)
                    open = false
                    return true
                }
            }
    }

    private func show() {
        text = String(format: "%g", current())
        open = true
    }

    /// Accepts "50", "50%", "12.5°", "3 px" and a comma as the decimal mark.
    static func parse(_ text: String) -> Double? {
        let allowed = Set("0123456789.,-+")
        let number = String(text.filter { allowed.contains($0) }).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(number), value.isFinite else { return nil }
        return value
    }
}

private struct ValueField: View {
    let title: String
    let hint: String
    @Binding var text: String
    /// Returns false when the text is not a number.
    let submit: (String) -> Bool
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            TextField(title, text: $text)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .monospacedDigit()
                .frame(width: 120)
                .focused($focused)
                .onSubmit { if !submit(text) { NSSound.beep() } }
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .onAppear { focused = true }
    }
}

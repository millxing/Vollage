import AppKit
import SwiftUI

/// Sends real mouse and key events through NSApp, so the checks use the same path as a person.
enum SliderInputChecks {
    @Observable final class Values {
        var slider = 0.2
        var hidden = 0.2
        var number = 10.0
    }

    private struct Probe: View {
        let values: Values
        var body: some View {
            VStack(spacing: 16) {
                // The second area is below the visible part of the scroll view, behind the text.
                // It is not a real slider, so only the double-click code can change its value.
                ScrollView {
                    VStack(spacing: 40) {
                        Slider(value: Binding(get: { values.slider }, set: { values.slider = $0 }), in: 0...1)
                            .resetOnDoubleClick { values.slider = 0.5 }
                        Color.clear.frame(height: 16)
                            .resetOnDoubleClick { values.hidden = 0.5 }
                    }
                }
                .frame(height: 24)
                Text("Value \(values.number)")
                    .frame(height: 60)
                    .typedValueEntry("Value", hint: "0 – 100", current: { values.number }) { values.number = min(100, max(0, $0)) }
            }
            .padding(24)
            .frame(width: 320, height: 180)
        }
    }

    static func run(check: (Bool, String) -> Void) async {
        let values = Values()
        let host = NSHostingView(rootView: Probe(values: values))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 180), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        await wait(0.3)

        let catchers = Self.catchers(in: host)
        // Window coordinates grow upward, so the visible slider is the highest one.
        guard let doubleClick = catchers.filter({ $0.kind == .doubleClick }).max(by: { $0.convert($0.bounds, to: nil).maxY < $1.convert($1.bounds, to: nil).maxY }),
              let secondary = catchers.first(where: { $0.kind == .secondaryClick }) else {
            check(false, "slider input click areas are present"); return
        }
        func point(_ view: NSView, x fraction: Double) -> NSPoint {
            view.convert(NSPoint(x: view.bounds.minX + view.bounds.width * fraction, y: view.bounds.midY), to: nil)
        }
        func mouse(_ type: NSEvent.EventType, _ location: NSPoint, clicks: Int, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }

        // A single click on the track moves the thumb. The slider tracks until the queued mouse-up.
        let right = point(doubleClick, x: 0.9)
        NSApp.postEvent(mouse(.leftMouseUp, right, clicks: 1), atStart: false)
        NSApp.sendEvent(mouse(.leftMouseDown, right, clicks: 1))
        await wait(0.1)
        check(values.slider > 0.6, "single click on slider still moves the thumb")

        NSApp.sendEvent(mouse(.leftMouseDown, right, clicks: 2))
        NSApp.sendEvent(mouse(.leftMouseUp, right, clicks: 2))
        await wait(0.1)
        check(values.slider == 0.5, "double-click on slider resets it to the default")

        values.slider = 0.2
        NSApp.sendEvent(mouse(.leftMouseDown, point(secondary, x: 0.5), clicks: 2))
        await wait(0.1)
        check(values.slider == 0.2, "double-click outside the slider does not reset it")
        check(values.hidden == 0.2, "double-click does not reset a slider that is scrolled out of view")

        NSApp.sendEvent(mouse(.rightMouseDown, point(secondary, x: 0.5), clicks: 1))
        await wait(0.5)
        guard let editor = NSApp.windows.first(where: { $0 !== window && $0.isVisible && $0.firstResponder is NSTextView })?.firstResponder as? NSTextView else {
            check(false, "right-click on a value opens a text field"); return
        }
        check(editor.string == "10", "value field starts with the current value")
        editor.selectAll(nil)
        editor.insertText("not a number", replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
        await wait(0.2)
        check(values.number == 10 && editor.window?.isVisible == true, "invalid typed value is ignored and the field stays open")
        editor.selectAll(nil)
        editor.insertText("42.5", replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
        await wait(0.5)
        check(values.number == 42.5, "typed value is applied on Return")
        check(!NSApp.windows.contains { $0 !== window && $0.isVisible && $0.firstResponder is NSTextView }, "value field closes after Return")

        NSApp.sendEvent(mouse(.leftMouseDown, point(secondary, x: 0.5), clicks: 1, flags: .control))
        await wait(0.5)
        if let field = NSApp.windows.first(where: { $0 !== window && $0.isVisible && $0.firstResponder is NSTextView })?.firstResponder as? NSTextView {
            check(field.string == "42.5", "Control-click also opens the value field")
            field.selectAll(nil)
            field.insertText("250", replacementRange: field.selectedRange())
            field.insertNewline(nil)
            await wait(0.5)
            check(values.number == 100, "typed value is limited to the range")
        } else { check(false, "Control-click also opens the value field") }
    }

    private static func catchers(in view: NSView) -> [ClickCatcher.CatcherView] {
        ((view as? ClickCatcher.CatcherView).map { [$0] } ?? []) + view.subviews.flatMap { catchers(in: $0) }
    }

    private static func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
}

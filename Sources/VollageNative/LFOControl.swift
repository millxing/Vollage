import SwiftUI
import FrameShiftEffects

/// The waveform button next to a slider. It assigns an LFO or a MIDI CC to that setting.
struct LFOControl: View {
    let model: CanvasModel
    let clip: Clip
    let effect: EffectInstance
    let param: ParamSpec
    @State private var open = false
    @State private var learning = false

    private var modulation: Modulation { clip.state.modulation ?? Modulation() }
    private var route: LFORoute? { modulation.routes.first(where: matches) }
    private var ccRoute: CCRoute? { modulation.controllers.first(where: matchesCC) }
    private func matches(_ route: LFORoute) -> Bool { route.effect == effect.id && route.parameter == param.key }
    private func matchesCC(_ route: CCRoute) -> Bool { route.effect == effect.id && route.parameter == param.key }
    private func edit(_ change: (inout Modulation) -> Void) {
        guard model.selection.count == 1, model.selected === clip else { return }
        model.edit { clip in
            var value = clip.state.modulation ?? Modulation()
            change(&value)
            clip.state.modulation = value.normalized
        }
    }
    private func assign(_ source: UUID?, create: Bool = false, midi: Bool = false) {
        let fresh = ClipLFO(timing: clip.effectLoopDuration > 0 ? .clipLoop : .projectBeat)
        edit { value in
            let depth = value.routes.first(where: matches)?.depth ?? 0.25
            // One setting has one source.
            value.routes.removeAll(where: matches)
            value.ccRoutes?.removeAll(where: matchesCC)
            if create { value.sources.append(fresh) }
            if let id = create ? fresh.id : source {
                value.routes.append(LFORoute(source: id, effect: effect.id, parameter: param.key, depth: depth))
            }
            if midi {
                value.ccRoutes = value.controllers + [CCRoute(controller: 1, effect: effect.id, parameter: param.key)]
            }
            // An oscillator lives as long as at least one slider uses it.
            value.sources.removeAll { source in !value.routes.contains { $0.source == source.id } }
        }
    }

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "waveform").foregroundStyle(route == nil && ccRoute == nil ? Color.secondary : Color.accentColor)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Modulate \(param.label)")
        .help("Assign an LFO or a MIDI CC to \(param.label)")
        .popover(isPresented: $open) {
            VStack(alignment: .leading, spacing: 12) {
                Text(param.label + " modulation").font(.headline)
                Menu {
                    ForEach(Array(modulation.sources.enumerated()), id: \.element.id) { index, source in
                        Button("LFO \(index + 1)") { assign(source.id) }
                    }
                    Button("New LFO") { assign(nil, create: true) }
                    Divider()
                    Button("MIDI CC") { assign(nil, midi: true) }
                        .disabled(ccRoute != nil)
                    if route != nil || ccRoute != nil {
                        Divider()
                        Button("Remove assignment") { learning = false; assign(nil) }
                    }
                } label: {
                    if let index = modulation.sources.firstIndex(where: { $0.id == route?.source }) {
                        Text("LFO \(index + 1)")
                    } else if let ccRoute {
                        Text("MIDI \(ccRoute.title)")
                    } else { Text("Choose Source") }
                }
                if let route, let source = modulation.sources.first(where: { $0.id == route.source }) {
                    Picker("Wave", selection: binding(source, \.shape)) {
                        Text("Sine").tag(ClipLFO.Shape.sine)
                        Text("Triangle").tag(ClipLFO.Shape.triangle)
                    }
                    Picker("Timing", selection: binding(source, \.timing)) {
                        Text("Clip Loop").tag(ClipLFO.Timing.clipLoop)
                        Text("Project Beat").tag(ClipLFO.Timing.projectBeat)
                    }
                    if source.timing == .clipLoop {
                        Stepper("\(source.cycles) \(source.cycles == 1 ? "cycle" : "cycles") per loop", value: binding(source, \.cycles), in: 1...16)
                    } else {
                        Picker("Beats per cycle", selection: binding(source, \.beats)) {
                            ForEach(ClipLFO.periods, id: \.self) { Text($0.formatted()).tag($0) }
                        }
                    }
                    Divider()
                    depthSlider(route.depth, default: LFORoute(source: route.source, effect: effect.id, parameter: param.key).depth) { value, depth in
                        if let i = value.routes.firstIndex(where: matches) { value.routes[i].depth = depth }
                    }
                } else if let ccRoute {
                    ccControls(ccRoute)
                }
            }.padding(16).frame(width: 248)
            .task(id: learning) { await learn() }
            .onDisappear { learning = false }
        }
    }

    @ViewBuilder private func ccControls(_ ccRoute: CCRoute) -> some View {
        Stepper("Controller  \(ccRoute.controller)", value: ccBinding(ccRoute, \.controller), in: 0...119)
            .disabled(learning)
        Picker("Channel", selection: ccBinding(ccRoute, \.channel)) {
            Text("Any").tag(Int?.none)
            ForEach(1...16, id: \.self) { Text("\($0)").tag(Int?.some($0)) }
        }
        .disabled(learning)
        HStack(spacing: 8) {
            Button(learning ? "Cancel" : "Learn") { learning.toggle() }
                .help("Assign the next MIDI CC that changes")
            if learning { Text("Move a control…").foregroundStyle(.secondary) }
        }
        CCMeter(route: ccRoute)
        Text(MIDIInput.shared.summary)
            .font(.caption).foregroundStyle(.secondary)
            .help("Select the MIDI input in Settings › MIDI Control")
        Divider()
        Picker("Mode", selection: ccBinding(ccRoute, \.mode)) {
            Text("Full Range").tag(CCRoute.Mode.fullRange)
            Text("Around Base").tag(CCRoute.Mode.aroundBase)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .help("Full Range: the CC sets the value from lowest to highest. Around Base: the CC moves the slider value up and down.")
        if ccRoute.mode == .aroundBase {
            depthSlider(ccRoute.depth, default: CCRoute(controller: 1, effect: effect.id, parameter: param.key).depth) { value, depth in
                if let i = value.ccRoutes?.firstIndex(where: matchesCC) { value.ccRoutes?[i].depth = depth }
            }
        }
    }

    @ViewBuilder private func depthSlider(_ depth: Double, default defaultDepth: Double,
                                          apply: @escaping (inout Modulation, Double) -> Void) -> some View {
        Text("Depth  \(depth.formatted(.percent.precision(.fractionLength(0))))")
            .help("Right-click to type a value.")
            .typedValueEntry("Depth", hint: "-100 – 100%", current: { (depth * 100).rounded() }) { typed in
                edit { apply(&$0, min(1, max(-1, typed / 100))) }
            }
        Slider(value: Binding(get: { depth }, set: { newValue in
            edit { apply(&$0, newValue) }
        }), in: -1...1, onEditingChanged: { active in
            if active { model.beginGesture() } else { model.endGesture() }
        }).accessibilityLabel("Modulation depth")
            .resetOnDoubleClick { edit { apply(&$0, defaultDepth) } }
    }

    /// Waits for a CC message newer than the one at the start, then assigns its controller and channel.
    private func learn() async {
        guard learning else { return }
        let store = MIDIInput.shared.store
        let start = store.lastMessage()?.sequence ?? 0
        while learning, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(30))
            if let message = store.lastMessage(), message.sequence > start {
                edit { value in
                    if let i = value.ccRoutes?.firstIndex(where: matchesCC) {
                        value.ccRoutes?[i].controller = message.controller
                        value.ccRoutes?[i].channel = message.channel
                    }
                }
                learning = false
            }
        }
    }

    private func binding<T>(_ source: ClipLFO, _ key: WritableKeyPath<ClipLFO, T>) -> Binding<T> {
        Binding(get: { source[keyPath: key] }, set: { newValue in
            edit { value in
                if let i = value.sources.firstIndex(where: { $0.id == source.id }) { value.sources[i][keyPath: key] = newValue }
            }
        })
    }

    private func ccBinding<T>(_ route: CCRoute, _ key: WritableKeyPath<CCRoute, T>) -> Binding<T> {
        Binding(get: { route[keyPath: key] }, set: { newValue in
            edit { value in
                if let i = value.ccRoutes?.firstIndex(where: matchesCC) { value.ccRoutes?[i][keyPath: key] = newValue }
            }
        })
    }
}

/// The last value received for a route's controller, with no smoothing.
private struct CCMeter: View {
    let route: CCRoute

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 15)) { _ in
            let raw = MIDIInput.shared.store.raw(channel: route.channel, controller: route.controller)
            HStack(spacing: 8) {
                ProgressView(value: Double(raw ?? 0), total: 127)
                    .accessibilityLabel("MIDI value")
                    .accessibilityValue(raw.map(String.init) ?? "No value yet")
                Text(raw.map(String.init) ?? "No value yet")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            .help("Last value received for \(route.title)")
        }
    }
}

struct ClockControls: View {
    let model: CanvasModel
    private var settings: ClockSettings { model.document.clock ?? ClockSettings() }
    private func binding<T>(_ key: WritableKeyPath<ClockSettings, T>) -> Binding<T> {
        Binding(get: { settings[keyPath: key] }, set: { newValue in
            guard model.canEdit else { return }
            model.checkpoint()
            var updated = settings
            updated[keyPath: key] = newValue
            model.document.clock = updated
            model.changed()
        })
    }
    var body: some View {
        Picker("Clock source", selection: binding(\.source)) {
            Text("Internal").tag(ClockSettings.Source.internalClock)
            Text("Ableton Link").tag(ClockSettings.Source.link)
        }
        if settings.source == .internalClock {
            Stepper("Tempo  \(settings.bpm.formatted()) BPM", value: binding(\.bpm), in: 20...400)
        } else {
            Text("\(model.clock.tempo.formatted(.number.precision(.fractionLength(1)))) BPM · \(model.clock.peerCount) Link peers")
            Toggle("Follow Start/Stop", isOn: binding(\.followStartStop))
                .help("Freeze beat-synced LFOs and synced videos when Link transport stops")
            if settings.followStartStop && model.clock.isStopped {
                Label("Transport stopped. Beat-synced LFOs and videos wait for Live to play. Live sends start and stop only when Start Stop Sync is on in its Link settings.",
                      systemImage: "pause.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

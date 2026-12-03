import AppKit
import CoreMIDI
import FrameShiftEffects

// MIDI CC checks. The live part sends through a real CoreMIDI virtual source, so it needs no IAC bus or Rack.
enum MIDIChecks {
    /// Model, project-format, parser, and smoothing checks. They need no media and no MIDI hardware.
    static func modelChecks(check: (Bool, String) -> Void) {
        var effect = EffectInstance(kind: .displacementMap)
        effect.set("amount", 0.1)
        let spec = effect.kind.spec("amount")!
        let lower = spec.range.lowerBound, upper = spec.range.upperBound, span = upper - lower
        func resolved(_ route: CCRoute, _ values: CCValues) -> Double {
            let modulation = Modulation(ccRoutes: [route])
            return modulation.resolve([effect], time: 0, duration: 1, beat: 0, cc: values)[0].value("amount")
        }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

        let full = CCRoute(controller: 20, effect: effect.id, parameter: "amount")
        check(near(resolved(full, CCValues([(1, 20, 0)])), lower) && near(resolved(full, CCValues([(1, 20, 127)])), upper)
              && near(resolved(full, CCValues([(1, 20, 64)])), lower + 64.0 / 127 * span),
              "MIDI CC full range maps 0 and 127 to the setting's lowest and highest values")
        var around = full
        around.mode = .aroundBase
        around.depth = 0.25
        check(near(resolved(around, CCValues([(1, 20, 64)])), 0.1)
              && near(resolved(around, CCValues([(1, 20, 127)])), min(upper, 0.1 + 0.25 * span))
              && near(resolved(around, CCValues([(1, 20, 0)])), max(lower, 0.1 - 0.25 * span)),
              "MIDI CC around base keeps the slider value at CC 64 and moves by depth at the ends")
        check(near(resolved(full, .empty), 0.1) && near(resolved(full, CCValues([(1, 21, 127)])), 0.1),
              "MIDI CC route keeps the slider value until its controller sends a value")
        var channelTwo = full
        channelTwo.channel = 2
        check(near(resolved(channelTwo, CCValues([(1, 20, 127)])), 0.1)
              && near(resolved(channelTwo, CCValues([(1, 20, 127), (2, 20, 0)])), lower)
              && near(resolved(full, CCValues([(2, 20, 0), (1, 20, 127)])), upper),
              "MIDI CC channel filter ignores other channels; Any uses the most recent channel")

        // Validation.
        let slit = EffectInstance(kind: .slitScan)
        let lfo = ClipLFO(timing: .clipLoop)
        func valid(_ modulation: Modulation, _ stack: [EffectInstance] = [effect]) -> Bool {
            (try? modulation.validate(stack: stack)) != nil
        }
        var bad = [full, full, full, full]
        bad[0].controller = 120
        bad[1].channel = 0
        bad[2].channel = 17
        bad[3].depth = 1.5
        check(valid(Modulation(ccRoutes: [full])) && valid(Modulation(ccRoutes: [channelTwo]))
              && bad.allSatisfy { !valid(Modulation(ccRoutes: [$0])) },
              "MIDI CC validation rejects CC 120–127, channels outside 1–16, and depth outside −1…1")
        check(!valid(Modulation(ccRoutes: [CCRoute(controller: 1, effect: slit.id, parameter: "span")]), [slit]),
              "MIDI CC validation rejects integer settings")
        check(!valid(Modulation(sources: [lfo], routes: [LFORoute(source: lfo.id, effect: effect.id, parameter: "amount")], ccRoutes: [full]))
              && !valid(Modulation(ccRoutes: [full, CCRoute(controller: 9, effect: effect.id, parameter: "amount")])),
              "one setting cannot have two sources")

        // Clean-up when effects change.
        var state = VideoState(path: "/tmp/none.mp4", sourcePath: "/tmp/none.mp4", name: "none", playbackPath: "/tmp/none.mp4")
        state.effectStack = [effect, slit]
        state.modulation = Modulation(ccRoutes: [full])
        state.effectStack = [effect]
        check(state.modulation == Modulation(ccRoutes: [full]), "a clip with only MIDI CC routes keeps them when another effect is removed")
        state.effectStack = [slit]
        check(state.modulation == nil, "removing an effect removes its MIDI CC routes")
        check(Modulation(ccRoutes: []).normalized == nil
              && Modulation(sources: [lfo], routes: [LFORoute(source: lfo.id, effect: effect.id, parameter: "amount")], ccRoutes: []).normalized?.ccRoutes == nil,
              "empty modulation becomes nil and an empty CC list is not saved")

        // Project format.
        let old = Data(#"{"sources":[],"routes":[]}"#.utf8)
        let decoded = try? JSONDecoder().decode(Modulation.self, from: old)
        let encodedOld = (try? JSONEncoder().encode(Modulation())).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let roundTrip = (try? JSONEncoder().encode(Modulation(ccRoutes: [around, channelTwo])))
            .flatMap { try? JSONDecoder().decode(Modulation.self, from: $0) }
        check(decoded != nil && decoded?.ccRoutes == nil && !encodedOld.contains("ccRoutes")
              && roundTrip == Modulation(ccRoutes: [around, channelTwo]),
              "LFO settings saved before MIDI CC still decode, and CC routes round-trip")

        // Parser: CC on channels 2 and 16, a note, a two-word message, and a channel mode message.
        let store = CCStore()
        store.smoothing = .off
        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        let words: [UInt32] = [0x2090_3C64, 0x20B1_0764, 0x3001_0000, 0x0000_0000, 0x20B0_7800, 0x20BF_777F]
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, words.count, words)
        withUnsafePointer(to: &list) { CCStore.parse($0, into: store) }
        check(store.raw(channel: 2, controller: 7) == 100 && store.raw(channel: 16, controller: 119) == 127
              && store.raw(channel: 1, controller: 60) == nil && store.raw(channel: 1, controller: 120) == nil
              && store.lastMessage()?.sequence == 2,
              "MIDI parser reads only Control Change messages and skips longer messages correctly")

        // Smoothing follows elapsed time, so two windows reading in one tick give the same result as one.
        func run(_ reads: [Double]) -> Double {
            let store = CCStore()
            store.smoothing = .high
            store.receive(channel: 1, controller: 1, value: 0, time: 0)
            _ = store.snapshot(now: 0)
            store.receive(channel: 1, controller: 1, value: 127, time: 0)
            var level = 0.0
            for now in reads { level = store.snapshot(now: now).level(channel: 1, controller: 1) ?? -1 }
            return level
        }
        let oneWindow = run([0.1, 0.2, 0.3]), twoWindows = run([0.1, 0.1, 0.2, 0.2, 0.3, 0.3])
        check(oneWindow > 0.5 && oneWindow < 0.9 && abs(oneWindow - twoWindows) < 1e-12,
              "MIDI smoothing glides by elapsed time and does not speed up with two windows")
        let first = CCStore()
        first.smoothing = .high
        first.receive(channel: 1, controller: 1, value: 127, time: 0)
        check(first.snapshot(now: 5).level(channel: 1, controller: 1) == 1, "first MIDI value applies at once, with no glide from zero")
    }

    /// Model and CoreMIDI checks with no window, for `Vollage --midi-selftest`.
    static func headless() async {
        var failures = 0
        func check(_ condition: Bool, _ name: String) {
            FileHandle.standardError.write(Data("\(condition ? "PASS" : "FAIL") \(name)\n".utf8))
            if !condition { failures += 1 }
        }
        modelChecks(check: check)
        do { try await coreMIDI(check: check) { _ in } } catch { check(false, "MIDI: \(error.localizedDescription)") }
        exit(failures == 0 ? 0 : 1)
    }

    /// Live checks through CoreMIDI and the Metal effect pipeline.
    static func live(_ model: CanvasModel, root: URL, check: (Bool, String) -> Void) async throws {
        modelChecks(check: check)
        defer { model.clear() }
        try await coreMIDI(check: check) { send in try await rendering(model, root: root, send: send, check: check) }
    }

    /// Connects a virtual source to the app-wide input, checks delivery, then runs `body` with a send function.
    private static func coreMIDI(check: (Bool, String) -> Void,
                                 _ body: (_ send: @escaping @MainActor (Int, Int, Int) -> Void) async throws -> Void) async throws {
        let midi = MIDIInput.shared
        let previousSelection = midi.selection, previousSmoothing = midi.smoothing
        var client = MIDIClientRef(), source = MIDIEndpointRef()
        guard MIDIClientCreateWithBlock("Vollage MIDI Check" as CFString, &client, nil) == noErr,
              MIDISourceCreateWithProtocol(client, "Vollage Check Source" as CFString, ._1_0, &source) == noErr else {
            throw VollageError.message("Unable to create a virtual MIDI source.")
        }
        defer {
            MIDIEndpointDispose(source)
            MIDIClientDispose(client)
            midi.selection = previousSelection
            midi.smoothing = previousSmoothing
        }
        var id: Int32 = 0
        MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &id)
        midi.smoothing = .off
        midi.selection = id
        for _ in 0..<40 where !midi.listening.contains(where: { $0.id == id }) {
            await wait(0.05)
            midi.connect()
        }
        check(midi.listening.map(\.id) == [id], "MIDI input connects to the selected source only")
        func send(_ controller: Int, _ value: Int, _ channel: Int) {
            var list = MIDIEventList()
            let packet = MIDIEventListInit(&list, ._1_0)
            let word = UInt32(0x20B0_0000) | UInt32(channel - 1) << 16 | UInt32(controller) << 8 | UInt32(value)
            _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, 1, [word])
            MIDIReceivedEventList(source, &list)
        }
        send(20, 99, 1)
        for _ in 0..<20 where midi.store.raw(channel: 1, controller: 20) != 99 { await wait(0.05) }
        check(midi.store.raw(channel: 1, controller: 20) == 99, "CoreMIDI delivers a CC from a virtual source")
        let sequence = midi.store.lastMessage()?.sequence ?? 0
        send(33, 5, 9)
        for _ in 0..<20 where midi.store.lastMessage()?.sequence == sequence { await wait(0.05) }
        let message = midi.store.lastMessage()
        check(message?.controller == 33 && message?.channel == 9 && message?.value == 5 && message!.sequence > sequence,
              "MIDI Learn sees the controller and channel of the newest message")
        try await body(send)
    }

    private static func rendering(_ model: CanvasModel, root: URL, send deliver: @escaping @MainActor (Int, Int, Int) -> Void,
                                  check: (Bool, String) -> Void) async throws {
        func send(_ controller: Int, _ value: Int, channel: Int = 1) { deliver(controller, value, channel) }

        // A paused still image draws again when the CC changes, and stays still when the CC stops.
        await model.importVideos([root.appendingPathComponent("effect-still.png"), root.appendingPathComponent("motion/Displacement.mp4")])
        guard model.clips.count == 2 else { throw VollageError.message("Missing MIDI test clips.") }
        let size = CGSize(width: 1280, height: 720)
        model.document.canvasWidth = size.width; model.document.canvasHeight = size.height
        model.arrange()
        let still = model.clips[0], video = model.clips[1]
        var effect = EffectInstance(kind: .displacementMap)
        effect.set("amount", 0.1)
        let full = CCRoute(controller: 20, effect: effect.id, parameter: "amount")
        model.select(still)
        model.edit {
            $0.state.effectStack = [effect]
            $0.state.modulation = Modulation(ccRoutes: [full])
        }
        model.togglePlayback()
        func amount(_ clip: Clip) -> Double? { clip.effectFrames?.lastStack.first?.value("amount") }
        func frame() throws -> NSBitmapImageRep {
            guard let data = model.compositor.png(clips: model.clips, size: size), let image = NSBitmapImageRep(data: data) else {
                throw VollageError.message("Unable to read the composed output.")
            }
            return image
        }
        send(20, 0)
        await wait(0.4)
        let low = try frame()
        let lowAmount = amount(still), serial = still.frameSerial
        send(20, 127)
        await wait(0.4)
        let high = try frame()
        check(lowAmount == 0 && amount(still) == 0.2 && still.frameSerial == serial,
              "paused clip follows MIDI CC 0 and 127 with no new decoded frame")
        check(pixelDifference(low, high, in: still.state) > 0.01, "MIDI CC change makes a visible change on a paused clip")
        await wait(0.3)
        check(pixelDifference(high, try frame(), in: still.state) < 0.001 && amount(still) == 0.2,
              "paused clip stays still when MIDI stops")

        // A looping video keeps playing and keeps its CC value across the loop.
        var around = CCRoute(channel: 3, controller: 21, effect: UUID(), parameter: "amount", mode: .aroundBase, depth: 0.25)
        var moving = EffectInstance(kind: .displacementMap)
        moving.set("amount", 0.05)
        around.effect = moving.id
        model.select(video)
        model.edit {
            $0.state.effectStack = [moving]
            $0.state.modulation = Modulation(ccRoutes: [around])
        }
        model.togglePlayback()
        send(21, 127, channel: 1)
        await wait(0.3)
        check(amount(video) == 0.05, "a route on channel 3 ignores channel 1")
        send(21, 127, channel: 3)
        let startSerial = video.frameSerial, startLoops = video.looper.loopCount
        await wait(video.duration + 0.6)
        check(video.looper.loopCount > startLoops && video.frameSerial > startSerial + 30,
              "video with a MIDI route keeps playing and loops (\(video.frameSerial - startSerial) new frames)")
        check(abs((amount(video) ?? 0) - 0.1) < 1e-9, "MIDI around-base value holds across the loop")

        // Save, scene, and reopen.
        model.captureScene(0)
        let project = root.appendingPathComponent("MIDI CC.vollage")
        try await ProjectStore.shared.save(model.snapshot(), to: project)
        let (saved, _) = try await ProjectStore.shared.load(project)
        check(saved.videos.map(\.modulation) == [Modulation(ccRoutes: [full]), Modulation(ccRoutes: [around])]
              && saved.scenes[0]?.videos.map(\.modulation) == saved.videos.map(\.modulation),
              "project and scene restore MIDI CC routes")
        model.togglePlayback()
    }

    private static func pixelDifference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, in clip: VideoState) -> Double {
        var total = 0.0
        for row in 1...12 {
            for column in 1...12 {
                let x = Int((clip.x + clip.width * Double(column) / 13) * Double(a.pixelsWide))
                let y = Int((clip.y + clip.height * Double(row) / 13) * Double(a.pixelsHigh))
                guard let c = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      let d = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return .infinity }
                total += abs(c.redComponent - d.redComponent) + abs(c.greenComponent - d.greenComponent) + abs(c.blueComponent - d.blueComponent)
            }
        }
        return total / (12 * 12 * 3)
    }

    private static func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
}

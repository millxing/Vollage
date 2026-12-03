import AbletonLink
import AppKit
import AVFoundation
import FrameShiftEffects
import SwiftUI

// The effects pilot needs real decoded frames and a real MP4 writer to verify timing.
enum EffectChecks {
    static func run(_ model: CanvasModel, root: URL, check: (Bool, String) -> Void) async throws {
        try await stillImageCheck(model, root: root, check: check)
        try await clockCheck(model, root: root, check: check)
        try await MIDIChecks.live(model, root: root, check: check)
        let media = root.appendingPathComponent("motion")
        let names = ["Displacement", "Slit-Scan", "Feedback", "Reference"]
        let urls = names.map { media.appendingPathComponent($0 + ".mp4") }
        await model.importVideos(urls)
        guard model.clips.count == 4 else { throw VollageError.message("Unable to load the effect test videos.") }
        let clips = model.clips
        let size = CGSize(width: 1920, height: 1080)
        model.document.canvasWidth = size.width
        model.document.canvasHeight = size.height
        model.arrange()
        model.document.folderPath = media.path
        model.document.count = 4
        model.folder = try await MediaLibrary.shared.files(in: media)

        let kinds: [EffectKind] = [.displacementMap, .slitScan, .videoFeedback]
        for (clip, kind) in zip(clips, kinds) {
            var effect = EffectInstance(kind: kind)
            switch kind {
            case .displacementMap: effect.set("source", 1); effect.set("amount", 0.12)
            case .slitScan: effect.set("span", 48)
            case .videoFeedback: effect.set("blend", 1); effect.set("amount", 0.72)
            default: break
            }
            model.select(clip)
            model.edit { $0.state.effectStack = [effect] }
        }
        await wait(2)
        check(clips.prefix(3).allSatisfy { $0.effectFrames?.image != nil }, "all three Metal effects render")
        check(clips[3].effectFrames == nil, "reference video uses the original frame")

        let oscillator = ClipLFO(timing: .clipLoop)
        let effect = clips[0].state.effectStack[0]
        let modulation = Modulation(sources: [oscillator], routes: [
            LFORoute(source: oscillator.id, effect: effect.id, parameter: "mix", depth: -0.2)
        ])
        clips[0].state.modulation = modulation
        model.document.clock = ClockSettings(bpm: 96)
        model.captureScene(0)
        model.renameScene(0, "Three Effects")
        let project = root.appendingPathComponent("FrameShift Effects Demo.vollage")
        try await ProjectStore.shared.save(model.snapshot(), to: project)
        let (saved, _) = try await ProjectStore.shared.load(project)
        let expected = clips.map { $0.state.effectStack }
        check(saved.clock == model.document.clock && saved.videos[0].modulation == modulation
              && saved.scenes[0]?.videos[0].modulation == modulation, "project and scene restore LFOs, routes and project clock")
        check(saved.videos.map(\.effectStack) == expected, "project reload restores effect settings")
        check(saved.scenes[0]?.videos.map(\.effectStack) == expected, "scene stores effect stacks")

        model.togglePlayback()
        await wait(0.35)
        let serials = clips.map(\.frameSerial)
        let effected = try frame(model, size: size)
        await wait(0.25)
        let stationary = try frame(model, size: size)
        check(clips.map(\.frameSerial) == serials && difference(effected, stationary, in: clips[2].state) < 0.001,
              "paused feedback remains stable across redraws and snapshots")

        for clip in clips.prefix(3) { clip.state.effectStack[0].isEnabled = false }
        await wait(0.15)
        let bypassed = try frame(model, size: size)
        for (clip, kind) in zip(clips, kinds) {
            check(difference(effected, bypassed, in: clip.state) > 0.01, "\(kind.title) makes a visible change")
        }
        check(difference(effected, bypassed, in: clips[3].state) < 0.001, "bypass leaves the reference tile unchanged")

        model.select(clips[0])
        model.edit {
            $0.state.effectStack = expected[0]
            $0.state.effectStack[0].set("mix", 0)
        }
        await wait(0.2)
        let transparent = try frame(model, size: size)
        let zeroMixDifference = difference(transparent, bypassed, in: clips[0].state)
        check(zeroMixDifference < 0.025, "zero Mix preserves source orientation and color (mean error \(String(format: "%.3f", zeroMixDifference)))")
        check(clips[0].frameSerial == serials[0], "paused parameter edits use the same decoded frame")
        model.edit { $0.state.effectStack[0].set("mix", 1) }
        await wait(0.2)
        let adjusted = try frame(model, size: size)
        check(difference(transparent, adjusted, in: clips[0].state) > 0.01, "Mix edits update the paused picture")
        model.undo()
        check(model.selected?.state.effectStack.first?.value("mix") == 0, "Undo restores the prior effect setting")
        model.redo()
        check(model.selected?.state.effectStack.first?.value("mix") == 1, "Redo restores the new effect setting")

        await wait(0.2)
        if let primary = model.selected {
            var second = EffectInstance(kind: .displacementMap)
            second.set("source", 2)
            second.set("amount", 0.18)
            model.edit { $0.state.effectStack.append(second) }
            await wait(0.2)
            let originalOrder = try frame(model, size: size)
            model.edit { $0.state.effectStack.swapAt(0, 1) }
            await wait(0.2)
            let changedOrder = try frame(model, size: size)
            check(difference(originalOrder, changedOrder, in: primary.state) > 0.01,
                  "reordering two effects changes their composed result")
        }

        model.recallScene(0)
        check(model.clips.map { $0.state.effectStack } == expected, "scene recall restores the effect stacks")
        await wait(1.25)
        let recorder = try OutputRecorder(url: root.appendingPathComponent("live-effects.mp4"), size: size)
        try await recorder.prepareAudio(model.clips.map(\.state))
        let feedback = model.clips[2]
        let feedbackFrames = feedback.effectFrames
        model.recording = recorder
        await wait(20)
        model.recording = nil
        let elapsed = ProcessInfo.processInfo.systemUptime - recorder.start
        try await recorder.finish()
        let fps = Double(recorder.frames) / elapsed
        check(recorder.frames >= 570, "Full HD live recording wrote \(recorder.frames)/600 nominal frames (\(String(format: "%.1f", fps)) fps)")
        check(feedback.effectFrames === feedbackFrames && feedback.looper.loopCount > 0,
              "recording and normal loops preserve the feedback renderer")

        // The same paused processed frame also passes through the real H.264 encoder.
        model.togglePlayback()
        await wait(0.3)
        let preview = try frame(model, size: size)
        let stillURL = root.appendingPathComponent("paused-effects.mp4")
        let still = try OutputRecorder(url: stillURL, size: size)
        try await still.prepareAudio(model.clips.map(\.state))
        model.recording = still
        await wait(0.45)
        model.recording = nil
        try await still.finish()
        let asset = AVURLAsset(url: stillURL)
        let generator = AVAssetImageGenerator(asset: asset)
        let recorded = NSBitmapImageRep(cgImage: try await generator.image(at: CMTime(seconds: 0.2, preferredTimescale: 600)).image)
        check(recorded.pixelsWide == 1920 && recorded.pixelsHigh == 1080, "recorded output is 1920 × 1080")
        check(model.clips.allSatisfy { difference(preview, recorded, in: $0.state) < 0.04 },
              "decoded MP4 matches the composed preview across all four tiles")

        model.select(feedback)
        let beforeSeek = feedback.effectFrames
        let beforeSeekSerial = feedback.frameSerial
        model.seek(1.75)
        await wait(0.6)
        check(feedback.effectFrames?.image != nil && feedback.effectFrames !== beforeSeek
              && feedback.frameSerial > beforeSeekSerial && abs(feedback.frameTime - 1.75) < 0.1,
              "paused seek clears history and processes the destination frame")
        let priorIDs = Set(model.clips.map(\.id))
        await model.shuffleNow()
        check(priorIDs.isDisjoint(with: model.clips.map(\.id)) && model.clips.map { $0.state.effectStack } == expected,
              "shuffle transfers settings to replacement videos")

        try await captureInspector(model, saved: saved, check: check)
    }

    private static func clockCheck(_ model: CanvasModel, root: URL, check: (Bool, String) -> Void) async throws {
        let clock = model.clock
        await model.importVideos([root.appendingPathComponent("effect-still.png"), root.appendingPathComponent("motion/Displacement.mp4")])
        guard model.clips.count == 2 else { throw VollageError.message("Missing Link test clips.") }
        for clip in model.clips {
            var effect = EffectInstance(kind: .displacementMap)
            effect.set("mix", 0.5)
            let lfo = ClipLFO(timing: .projectBeat)
            clip.state.effectStack = [effect]
            clip.state.modulation = Modulation(sources: [lfo], routes: [
                LFORoute(source: lfo.id, effect: effect.id, parameter: "mix", depth: 0.3)
            ])
        }
        defer { model.document.clock = nil; model.clear() }
        let internalClock = ProjectClock()
        var settings = ClockSettings()
        _ = internalClock.sample(settings, now: 0)
        check(internalClock.sample(settings, now: 1) == 2, "internal clock advances two beats at 120 BPM")
        settings.source = .link
        settings.followStartStop = true
        model.document.clock = settings
        func beat() -> Double { clock.beat }
        await wait(2)
        guard clock.peerCount == 0 else {
            print("SKIP Link tempo and transport test while another session is active.")
            return
        }
        let other = abl_link_create(120)
        let state = abl_link_create_session_state()
        defer { abl_link_destroy_session_state(state); abl_link_destroy(other) }
        abl_link_enable_start_stop_sync(other, true)
        abl_link_enable(other, true)
        for _ in 0..<50 {
            await wait(0.1)
            if clock.peerCount == 1 && abl_link_num_peers(other) == 1 { break }
        }
        guard clock.peerCount == 1 && abl_link_num_peers(other) == 1 else {
            throw VollageError.message("Test Link peers did not discover each other.")
        }
        func send(_ playing: Bool, bpm: Double) {
            abl_link_capture_app_session_state(other, state)
            let now = abl_link_clock_micros(other)
            abl_link_set_tempo(state, bpm, now)
            abl_link_set_is_playing(state, playing, UInt64(now))
            abl_link_commit_app_session_state(other, state)
        }
        send(true, bpm: 96)
        await wait(0.4)
        let a = beat()
        let mix = model.clips[0].effectFrames?.lastStack.first?.value("mix")
        await wait(0.3)
        check(beat() > a && abs(clock.tempo - 96) < 0.01, "Link peer tempo and start drive the project clock")
        let levels = model.clips.compactMap { $0.effectFrames?.lastStack.first?.value("mix") }
        check(levels.count == 2 && levels[0] == levels[1] && levels[0] != mix && model.clips[0].duration != model.clips[1].duration,
              "two different-length clips render matching beat modulation after the peer changes tempo")
        send(false, bpm: 132)
        await wait(0.4)
        let b = beat()
        await wait(0.25)
        check(beat() == b && abs(clock.tempo - 132) < 0.01, "Link stop freezes the beat across a tempo change")
        settings.followStartStop = false
        model.document.clock = settings
        let c = beat()
        await wait(0.25)
        check(beat() > c, "beat continues with Follow Start/Stop off")
    }

    static func captureInspector(_ model: CanvasModel, saved: DocumentState, check: (Bool, String) -> Void) async throws {
        guard let directory = ProcessInfo.processInfo.environment["VOLLAGE_SNAPSHOTS"] else { return }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        model.apply(saved)
        model.select(model.clips[0])
        model.window?.setContentSize(NSSize(width: 1320, height: 940))
        let panels = [("Video", "effects"), ("Setup", "clock")]
        for (panel, prefix) in panels {
            model.panel = panel
            for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: appearance)
                await wait(0.5)
                let path = "\(directory)/\(prefix)-\(mode).png"
                if model.window?.isKeyWindow == true && NSApp.isActive {
                    await NativeChecks.capture(path, model, check)
                } else {
                    // AppKit controls and scroll views need a host even when the screen is locked.
                    let bounds = CGRect(x: 0, y: 0, width: CanvasModel.sidebarWidth, height: 900)
                    let host = NSHostingView(rootView: InspectorView(model: model)
                        .frame(width: bounds.width, height: bounds.height)
                        .environment(\.colorScheme, mode == "light" ? .light : .dark))
                    let offscreen = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
                    offscreen.appearance = NSAppearance(named: appearance)
                    offscreen.contentView = host
                    host.layoutSubtreeIfNeeded()
                    host.displayIfNeeded()
                    guard let image = host.bitmapImageRepForCachingDisplay(in: bounds) else {
                        throw VollageError.message("Unable to render the offscreen Effects inspector.")
                    }
                    host.cacheDisplay(in: bounds, to: image)
                    guard let data = image.representation(using: .png, properties: [:]) else {
                        throw VollageError.message("Unable to save the offscreen Effects inspector.")
                    }
                    try data.write(to: URL(fileURLWithPath: path))
                    withExtendedLifetime(offscreen) {}
                    check(true, "offscreen \(panel) inspector snapshot (\(mode))")
                }
            }
        }
    }

    // A still picture has no motion, but Video Feedback and Scanline Distortion must still change it.
    private static func stillImageCheck(_ model: CanvasModel, root: URL, check: (Bool, String) -> Void) async throws {
        let bars = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 480, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bars)
        let colors: [NSColor] = [.red, .green, .blue, .yellow, .cyan, .magenta, .white, .orange]
        for (index, color) in colors.enumerated() { color.setFill(); NSRect(x: index * 80, y: 0, width: 80, height: 480).fill() }
        NSColor.black.setFill(); NSRect(x: 100, y: 120, width: 440, height: 240).fill()
        NSGraphicsContext.restoreGraphicsState()
        let url = root.appendingPathComponent("effect-still.png")
        try bars.representation(using: .png, properties: [:])!.write(to: url)
        model.clear()
        await model.importVideos([url])
        guard let clip = model.clips.first else { throw VollageError.message("Unable to load the still image.") }
        let size = CGSize(width: 1280, height: 720)
        model.document.canvasWidth = size.width; model.document.canvasHeight = size.height
        model.arrange()
        model.select(clip)
        model.edit { $0.state.effectStack = [EffectInstance(kind: .displacementMap)] }
        await wait(0.5)
        check(clip.duration == 20, "default PNG noise uses a twenty-second loop")
        model.togglePlayback()
        func sample(at seconds: Double) async throws -> NSBitmapImageRep {
            clip.seek(to: seconds)
            for _ in 0..<60 {
                await wait(0.03)
                if !clip.isSeeking, clip.effectFrames?.image != nil, abs(clip.frameTime - seconds) < 0.05 {
                    return try frame(model, size: size)
                }
            }
            throw VollageError.message("PNG effect seek did not reach the requested frame.")
        }
        let start = try await sample(at: 0)
        let middle = try await sample(at: 10)
        let end = try await sample(at: clip.duration - 1.0 / 30)
        check(difference(start, end, in: clip.state) < difference(start, middle, in: clip.state),
              "PNG noise returns to its starting pattern at the full loop boundary")
        clip.seek(to: clip.duration - 0.2)
        let still = clip.lastImage
        model.togglePlayback()
        await wait(0.5)
        check(still != nil && clip.lastImage === still && clip.frameTime < 1 && clip.player.rate == 0,
              "live PNG effects cross the loop boundary using one decoded picture")
        model.togglePlayback()
        var kaleidoscope = EffectInstance(kind: .temporalKaleidoscope)
        kaleidoscope.set("delay", 0)
        kaleidoscope.set("rotation", 90)
        let sweep = ClipLFO(timing: .clipLoop)
        clip.state.effectStack = [kaleidoscope]
        clip.state.modulation = Modulation(sources: [sweep], routes: [
            LFORoute(source: sweep.id, effect: kaleidoscope.id, parameter: "rotation", depth: 0.06)
        ])
        let first = try await sample(at: 0)
        let peak = try await sample(at: clip.duration / 4)
        let last = try await sample(at: clip.duration - 1.0 / 30)
        check(difference(first, last, in: clip.state) < difference(first, peak, in: clip.state)
              && difference(first, peak, in: clip.state) > 0.01, "PNG rotation LFO sweeps visibly and closes at the seam")
        model.togglePlayback()
        for _ in 0..<3 {
            clip.seek(to: clip.duration - 0.12)
            await wait(0.25)
            check(clip.frameTime < 1 && clip.effectFrames?.image != nil, "live PNG rotation crosses the loop seam")
        }
        for kind in [EffectKind.videoFeedback, .scanlineDistortion] {
            model.select(clip)
            model.edit { $0.state.effectStack = [] }
            await wait(0.5)
            let plain = try frame(model, size: size)
            var effect = EffectInstance(kind: kind)
            if kind == .videoFeedback { effect.set("blend", 1); effect.set("amount", 0.85) }
            model.edit { $0.state.effectStack = [effect] }
            await wait(2)
            let changed = try frame(model, size: size)
            check(difference(plain, changed, in: clip.state) > 0.01, "\(kind.title) changes a still image")
        }
        model.edit { $0.state.effectStack = [] }
        model.clear()
    }

    private static func frame(_ model: CanvasModel, size: CGSize) throws -> NSBitmapImageRep {
        guard let data = model.compositor.png(clips: model.clips, size: size),
              let image = NSBitmapImageRep(data: data) else {
            throw VollageError.message("Unable to read the composed output.")
        }
        return image
    }

    private static func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, in clip: VideoState) -> Double {
        let width = Double(a.pixelsWide), height = Double(a.pixelsHigh)
        var total = 0.0
        for row in 1...12 {
            for column in 1...12 {
                let x = Int((clip.x + clip.width * Double(column) / 13) * width)
                let y = Int((clip.y + clip.height * Double(row) / 13) * height)
                guard let c = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      let d = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return .infinity }
                total += abs(c.redComponent - d.redComponent) + abs(c.greenComponent - d.greenComponent) + abs(c.blueComponent - d.blueComponent)
            }
        }
        return total / (12 * 12 * 3)
    }

    private static func wait(_ duration: Double) async { try? await Task.sleep(for: .seconds(duration)) }
}

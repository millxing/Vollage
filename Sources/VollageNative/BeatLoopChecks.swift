import AVFoundation
import CoreImage

/// Beat sync checks on a real decoded video. In ramp.mp4, frame n has luma 16 + 3n (60 frames, 2 seconds).
enum BeatLoopChecks {
    static func run(root: URL, check: (Bool, String) -> Void) async {
        mathChecks(check: check)
        await linkStopChecks(check: check)
        let url = root.appendingPathComponent("ramp.mp4")
        guard let prepared = try? await MediaLibrary.shared.prepare(url) else {
            check(false, "beat sync test video imports"); return
        }
        let context = CIContext(options: [.cacheIntermediates: false])

        var state = prepared
        state.beatLoop = BeatLoop(beats: 4, direction: .forward)
        let clip = Clip(state, globalPaused: false)
        guard await waitFor({ clip.duration > 1.9 }) else { check(false, "beat sync test video loads"); return }
        check(clip.player.rate == 0, "a synced video stops its player, so its sound is off")

        // At 120 BPM a 4-beat pass takes 2 s, which needs all 60 frames.
        clip.follow(beat: 0, tempo: 120)
        guard await waitFor({ clip.beatStatus == .ready }) else {
            check(false, "beat sync decodes frames: \(clip.beatStatus)"); return
        }
        check(clip.beatFrames?.count == 60 && clip.beatFrames?.isComplete == true, "a pass slower than the video keeps every frame")

        /// The frame shown at a beat: its index from its timestamp, and its brightness from the picture.
        func shown(atBeat beat: Double) -> (index: Double, luma: Double) {
            clip.follow(beat: beat, tempo: 120)
            guard let image = clip.frame() else { return (-1, -1) }
            let average = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(average, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return (clip.frameTime * 30, Double(pixel[0]))
        }
        func frameIndex(atBeat beat: Double) -> Double { shown(atBeat: beat).index }
        func near(_ value: Double, _ expected: Double) -> Bool { abs(value - expected) <= 0.5 }
        func rising(_ values: [Double]) -> Bool { zip(values, values.dropFirst()).allSatisfy { $0 < $1 } }

        // One beat is 0.5 s, which is 15 frames.
        let forwardShown = [0, 1, 2, 3, 4].map { shown(atBeat: $0) }
        let forward = forwardShown.map(\.index)
        check(near(forward[0], 0) && near(forward[1], 15) && near(forward[2], 30) && near(forward[3], 45) && near(forward[4], 0),
              "forward sync shows the frame for each beat and starts again after the pass: \(forward.map { Int($0.rounded()) })")
        check(rising(forwardShown.prefix(4).map(\.luma)) && forwardShown[4].luma == forwardShown[0].luma,
              "forward sync pictures get brighter in frame order: \(forwardShown.map { Int($0.luma) })")
        let lateStart = frameIndex(atBeat: 1001)
        check(near(lateStart, 15), "forward sync uses the beat position in the bar, also many bars later")

        clip.state.beatLoop?.direction = .backward
        let backwardShown = [0, 1, 2, 3].map { shown(atBeat: $0) }
        let backward = backwardShown.map(\.index)
        check(near(backward[0], 59) && near(backward[1], 45) && near(backward[2], 30) && near(backward[3], 15),
              "backward sync plays the frames in reverse: \(backward.map { Int($0.rounded()) })")
        check(rising(backwardShown.reversed().map(\.luma)), "backward sync pictures get darker: \(backwardShown.map { Int($0.luma) })")

        clip.state.beatLoop?.direction = .pendulum
        let pendulum = [0, 1, 2, 3, 4, 5, 6, 7].map { frameIndex(atBeat: $0) }
        check(near(pendulum[1], 15) && near(pendulum[3], 45) && near(pendulum[4], 59) && near(pendulum[5], 45) && near(pendulum[7], 15),
              "pendulum sync goes forward for one pass and back for the next: \(pendulum.map { Int($0.rounded()) })")
        check(clip.beatFrames?.count == 60, "changing the direction keeps the decoded frames")

        clip.state.beatLoop?.direction = .forward
        clip.state.paused = true
        let held = frameIndex(atBeat: 1)
        let stillHeld = frameIndex(atBeat: 3)
        check(near(held, stillHeld), "a paused synced video keeps its frame")
        clip.state.paused = false

        // The real clock moves the video in step with time.
        let clock = ProjectClock()
        let settings = ClockSettings(source: .internalClock, bpm: 120)
        let start = ProcessInfo.processInfo.systemUptime
        clip.follow(beat: clock.sample(settings, now: start), tempo: clock.tempo)
        let first = clip.playbackPosition
        try? await Task.sleep(for: .seconds(0.5))
        let now = ProcessInfo.processInfo.systemUptime
        clip.follow(beat: clock.sample(settings, now: now), tempo: clock.tempo)
        // 4 beats at 120 BPM play the 2-second video at normal speed.
        let moved = (clip.playbackPosition - first + 2).truncatingRemainder(dividingBy: 2)
        check(abs(moved - (now - start)) < 0.02, "the project clock moves a synced video at the beat rate")

        let last = clip.playbackPosition
        clip.state.beatLoop = nil
        guard await waitFor({ clip.player.rate == 1 && !clip.isSeeking }) else {
            check(false, "turning sync off starts the player again"); return
        }
        let resumed = clip.player.currentTime().seconds
        check(resumed >= last - 0.05 && resumed < last + 0.5 && clip.beatFrames == nil,
              "turning sync off continues from the synced frame and frees the frames")
        clip.player.pause()

        // A fast pass needs fewer frames. A slower tempo later asks for more.
        var fast = prepared
        fast.beatLoop = BeatLoop(beats: 1, direction: .forward)
        let short = Clip(fast, globalPaused: false)
        _ = await waitFor({ short.duration > 1.9 })
        short.follow(beat: 0, tempo: 400)
        _ = await waitFor({ short.beatStatus == .ready })
        let fewer = short.beatFrames?.count ?? 0
        check(fewer == 6 && short.beatFrames?.isComplete == false, "a fast pass keeps only the frames the canvas can show: \(fewer)")
        short.follow(beat: 0, tempo: 60)
        _ = await waitFor({ (short.beatFrames?.count ?? 0) > fewer })
        // At 60 BPM one beat is 1 s: 30 canvas frames plus 25% spare.
        check(short.beatFrames?.count == 38, "a slower tempo decodes more frames: \(short.beatFrames?.count ?? 0)")
        short.player.pause()

        if let small = try? await BeatFrames.load(url: url, needed: 60, budget: 60 * 80 * 45 * 3 / 2) {
            // Row padding adds a little memory, so check the frame size.
            check(small.pixelSize.width <= 80 && small.pixelSize.height <= 46 && small.count == 60,
                  "frames shrink to fit the memory limit: \(small.pixelSize)")
        } else { check(false, "frames shrink to fit the memory limit") }

        await recordingChecks(root: root, check: check)
        await projectChecks(prepared, check: check)
    }

    /// A synced video has no sound, so an MP4 recording must have no sound from it too.
    /// The unsynced recording shows that the same test hears the clip when its sound is on.
    private static func recordingChecks(root: URL, check: (Bool, String) -> Void) async {
        guard let red = try? await MediaLibrary.shared.prepare(root.appendingPathComponent("red.mp4")) else {
            check(false, "beat sync recording test video imports"); return
        }
        for synced in [false, true] {
            var state = red
            state.muted = false
            state.beatLoop = synced ? BeatLoop(beats: 4, direction: .forward) : nil
            let clip = Clip(state, globalPaused: false)
            let name = synced ? "synced" : "unsynced"
            guard await waitFor({ clip.duration > 1.9 }) else { check(false, "\(name) recording test video loads"); return }
            let url = root.appendingPathComponent("beat-audio-\(name).mp4")
            do {
                let recorder = try OutputRecorder(url: url, size: CGSize(width: 128, height: 72))
                try await recorder.prepareAudio([clip.state])
                let compositor = Compositor()
                let end = ProcessInfo.processInfo.systemUptime + 1.2
                while ProcessInfo.processInfo.systemUptime < end {
                    try recorder.append([clip], compositor: compositor)
                    try? await Task.sleep(for: .milliseconds(10))
                }
                try await recorder.finish()
                clip.player.pause()
                guard let pcm = try await MediaLibrary.shared.audio(url.path) else {
                    check(false, "\(name) recording has an audio track"); continue
                }
                let peak = pcm.withUnsafeBytes { $0.bindMemory(to: Float.self).reduce(Float(0)) { max($0, abs($1)) } }
                if synced {
                    check(peak < 0.001, "an MP4 recording has no sound from a synced video (peak \(peak))")
                } else {
                    check(peak > 0.05, "an MP4 recording has the sound of an unsynced video (peak \(peak))")
                }
            } catch { check(false, "\(name) recording: \(error.localizedDescription)") }
        }
    }

    private static func mathChecks(check: (Bool, String) -> Void) {
        let forward = BeatLoop(beats: 4, direction: .forward)
        let backward = BeatLoop(beats: 4, direction: .backward)
        let pendulum = BeatLoop(beats: 4, direction: .pendulum)
        check(forward.fraction(atBeat: 1) == 0.25 && forward.fraction(atBeat: -1) == 0.75 && forward.fraction(atBeat: 4) == 0,
              "forward position follows the beat, also before beat 0")
        check(backward.fraction(atBeat: 1) == 0.75 && backward.fraction(atBeat: 0) < 1,
              "backward position runs from the end to the start")
        check(pendulum.fraction(atBeat: 2) == 0.5 && pendulum.fraction(atBeat: 6) == 0.5 && pendulum.fraction(atBeat: 8) == 0
              && pendulum.fraction(atBeat: 3) == pendulum.fraction(atBeat: 5),
              "pendulum position takes two passes for one cycle")
        check(!BeatLoop(beats: 3).isValid && BeatLoop(beats: 64).isValid, "beat sync accepts only the listed lengths")
        let allPaused = BeatLoop.holdReason(allPaused: true, videoPaused: true, clockStopped: true) ?? ""
        let waiting = BeatLoop.holdReason(allPaused: false, videoPaused: false, clockStopped: true) ?? ""
        check(allPaused.hasPrefix("Pause All") && waiting.contains("Start Stop Sync")
              && BeatLoop.holdReason(allPaused: false, videoPaused: false, clockStopped: false) == nil,
              "a synced video that holds its frame says why")
    }

    /// Whether Live plays or not, the stopped state must match a beat that does not move.
    private static func linkStopChecks(check: (Bool, String) -> Void) async {
        let clock = ProjectClock()
        for follow in [false, true] {
            let settings = ClockSettings(source: .link, bpm: 120, followStartStop: follow)
            _ = clock.sample(settings, now: ProcessInfo.processInfo.systemUptime)
            try? await Task.sleep(for: .seconds(0.3))
            let before = clock.sample(settings, now: ProcessInfo.processInfo.systemUptime)
            try? await Task.sleep(for: .seconds(0.3))
            let after = clock.sample(settings, now: ProcessInfo.processInfo.systemUptime)
            check(clock.isStopped == (after == before) && (follow || !clock.isStopped),
                  "Link stopped state matches the beat (Follow Start/Stop \(follow ? "on" : "off"), stopped \(clock.isStopped))")
        }
        _ = clock.sample(ClockSettings(), now: ProcessInfo.processInfo.systemUptime)
        check(!clock.isStopped, "the internal clock is never stopped")
    }

    private static func projectChecks(_ prepared: VideoState, check: (Bool, String) -> Void) async {
        guard let dataRoot = ProcessInfo.processInfo.environment["VOLLAGE_DATA_ROOT"] else { return }
        let folder = URL(fileURLWithPath: dataRoot).appendingPathComponent("beat-sync")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("beat-sync.vollage")
        var document = DocumentState()
        var video = prepared
        video.beatLoop = BeatLoop(beats: 8, direction: .pendulum)
        document.videos = [video]
        do {
            try await ProjectStore.shared.save(document, to: file)
            let (loaded, _) = try await ProjectStore.shared.load(file)
            check(loaded.videos.first?.beatLoop == video.beatLoop, "beat sync settings save and open")
        } catch { check(false, "beat sync settings save and open: \(error.localizedDescription)") }
        do {
            try await ProjectStore.shared.save(document, to: file, embeddingMedia: true)
            check(false, "the legacy format refuses beat sync")
        } catch { check(true, "the legacy format refuses beat sync") }
        document.videos[0].beatLoop?.beats = 3
        do {
            try await ProjectStore.shared.save(document, to: file)
            _ = try await ProjectStore.shared.load(file)
            check(false, "opening a project with an invalid beat length fails")
        } catch { check(true, "opening a project with an invalid beat length fails") }
    }

    private static func waitFor(_ condition: () -> Bool, seconds: Double = 10) async -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < end else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}

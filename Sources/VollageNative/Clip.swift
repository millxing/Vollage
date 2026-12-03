import AVFoundation
import Observation
import CoreImage
import ImageIO

@Observable final class Clip: Identifiable {
    var state: VideoState {
        didSet {
            if state.effects != oldValue.effects { pngLoop?.update(for: state.effectStack) }
            if state.beatLoop != oldValue.beatLoop { beatLoopChanged(from: oldValue.beatLoop) }
            sync()
        }
    }
    @ObservationIgnored private var pngLoop: PNGEffectLoop?
    var effectLoopDuration: Double { pngLoop?.duration ?? 0 }
    var id: String { state.id }
    let player: AVQueuePlayer
    let looper: AVPlayerLooper
    var rating = 0
    @ObservationIgnored var globalPaused = false
    @ObservationIgnored var output: AVPlayerItemVideoOutput?
    @ObservationIgnored var outputItem: AVPlayerItem?
    @ObservationIgnored private(set) var lastImage: CIImage?
    @ObservationIgnored private(set) var frameSerial: UInt64 = 0
    @ObservationIgnored private(set) var frameTime = 0.0
    @ObservationIgnored private(set) var isSeeking = false
    @ObservationIgnored private var seekSerial: UInt64 = 0
    @ObservationIgnored var effectFrames: EffectFrames?

    enum BeatStatus: Equatable { case off, preparing, ready, failed(String) }
    /// Beat sync state for the inspector.
    private(set) var beatStatus = BeatStatus.off
    @ObservationIgnored private(set) var beatFrames: BeatFrames?
    @ObservationIgnored private var beatTask: Task<Void, Never>?
    @ObservationIgnored private var beatGeneration = 0
    @ObservationIgnored private var beatFailed = false
    /// Clip time set by the clock. nil until the first clock tick after sync starts.
    @ObservationIgnored private(set) var beatPosition: Double?
    /// Still PNGs use their own effect clock and cannot sync to the beat.
    var isStill: Bool { pngLoop != nil }
    var isBeatSynced: Bool { state.beatLoop != nil && pngLoop == nil }
    /// The clip sound is on: the same rule for live playback and for MP4 recordings.
    var isAudible: Bool { !globalPaused && !state.paused && !state.muted && state.speed > 0 && !isBeatSynced }
    init(_ state: VideoState, globalPaused: Bool) {
        let url = URL(fileURLWithPath: state.path)
        if url.pathExtension.lowercased() == "png", let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           CGImageSourceGetCount(source) == 1 {
            pngLoop = PNGEffectLoop()
        }
        self.state = state; self.globalPaused = globalPaused
        player = AVQueuePlayer()
        let item = AVPlayerItem(url: URL(fileURLWithPath: state.playbackPath))
        item.audioTimePitchAlgorithm = .varispeed
        looper = AVPlayerLooper(player: player, templateItem: item)
        pngLoop?.update(for: state.effectStack)
        sync()
        if state.time > 0 { seek(to: state.time) }
    }
    func sync() {
        player.isMuted = state.muted; player.volume = state.volume
        let rate: Float = globalPaused || state.paused ? 0 : state.speed
        pngLoop?.setRate(rate)
        // Beat sync shows frames from memory. The player stops, so the clip sound is off.
        let decoderRate: Float = pngLoop != nil || isBeatSynced ? 0 : rate
        if player.rate != decoderRate { player.rate = decoderRate }
    }
    func snapshot() -> VideoState {
        var copy = state
        let time = playbackPosition
        if time.isFinite { copy.time = max(0, time) }
        return copy
    }
    var duration: Double {
        if let pngLoop { return pngLoop.duration }
        let value = player.currentItem?.duration.seconds ?? 0
        return value.isFinite ? max(0, value) : 0
    }
    var playbackPosition: Double {
        if isBeatSynced, let beatPosition { return beatPosition }
        return pngLoop?.position ?? player.currentTime().seconds
    }

    /// Sets the clip time from the project clock. A paused clip keeps its frame.
    func follow(beat: Double, tempo: Double) {
        guard let loop = state.beatLoop, pngLoop == nil else { return }
        let length = duration
        guard length > 0 else { return }
        requestBeatFrames(loop, tempo: tempo)
        guard !(globalPaused || state.paused) || beatPosition == nil else { return }
        beatPosition = loop.fraction(atBeat: beat) * length
    }

    private func requestBeatFrames(_ loop: BeatLoop, tempo: Double) {
        guard beatTask == nil, !beatFailed else { return }
        let pass = BeatFrames.passFrames(loop, tempo: tempo)
        // A slower tempo or a longer pass needs more frames. Keep the frames until the new set is ready.
        if let frames = beatFrames, frames.isComplete || Double(frames.count) >= pass * 0.8 { return }
        let needed = max(2, Int((pass * 1.25).rounded(.up)))
        let url = URL(fileURLWithPath: state.playbackPath)
        let generation = beatGeneration
        if beatFrames == nil { beatStatus = .preparing }
        beatTask = Task { [weak self] in
            do {
                let frames = try await BeatFrames.load(url: url, needed: needed)
                guard let self, generation == self.beatGeneration else { return }
                self.beatTask = nil
                self.beatFrames = frames
                self.beatStatus = .ready
            } catch {
                guard let self, generation == self.beatGeneration else { return }
                self.beatTask = nil
                self.beatFailed = true
                self.beatStatus = .failed(error.localizedDescription)
            }
        }
    }

    private func beatLoopChanged(from old: BeatLoop?) {
        beatFailed = false
        guard state.beatLoop == nil else { return }
        beatGeneration &+= 1
        beatTask?.cancel()
        beatTask = nil
        beatFrames = nil
        beatStatus = .off
        // Normal playback continues from the frame that sync showed last.
        if let position = beatPosition {
            beatPosition = nil
            seek(to: position)
        }
    }

    func seek(to time: Double) {
        // The clock sets the time of a synced clip.
        guard !isBeatSynced else { return }
        if pngLoop != nil {
            pngLoop?.seek(to: time)
            effectFrames = nil
            return
        }
        seekSerial &+= 1
        let request = seekSerial
        isSeeking = true
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, request == self.seekSerial else { return }
                self.lastImage = nil
                self.effectFrames = nil
                self.isSeeking = false
            }
        }
    }
    func frame() -> CIImage? {
        if isBeatSynced, let frames = beatFrames, let beatPosition {
            let (image, time) = frames.image(at: beatPosition)
            let shown = oriented(image)
            updateSampleTime(time)
            lastImage = shown
            return shown
        }
        guard !isSeeking else { return lastImage }
        if let pngLoop, let lastImage {
            updateSampleTime(pngLoop.sampleTime)
            return lastImage
        }
        if outputItem !== player.currentItem {
            if let output, let outputItem { outputItem.remove(output) }
            let next = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            player.currentItem?.add(next); output = next; outputItem = player.currentItem
        }
        let time = player.currentTime()
        var displayTime = CMTime.invalid
        // Only effect videos need to know when a frame is new. Plain videos fetch every tick, as before.
        if let output, (lastImage == nil || state.effects?.isEmpty != false || output.hasNewPixelBuffer(forItemTime: time)),
           let pixel = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &displayTime) {
            let frame = oriented(CIImage(cvPixelBuffer: pixel))
            let shownTime = pngLoop?.sampleTime
                ?? (displayTime.seconds.isFinite ? displayTime.seconds : 0)
            updateSampleTime(shownTime)
            lastImage = frame
        }
        return lastImage
    }
    private func oriented(_ frame: CIImage) -> CIImage {
        guard let t = state.orientation, t.count == 6 else { return frame }
        // Track display matrices use top-left coordinates; Core Image uses bottom-left.
        let flip = CGAffineTransform(scaleX: 1, y: -1)
        let transform = CGAffineTransform(a: t[0], b: t[1], c: t[2], d: t[3], tx: t[4], ty: t[5])
        return frame.transformed(by: flip).transformed(by: transform).transformed(by: flip)
    }
    private func updateSampleTime(_ seconds: Double) {
        if lastImage == nil || seconds != frameTime { frameSerial &+= 1 }
        frameTime = seconds
    }
    var originalURL: URL {
        let source = URL(fileURLWithPath: state.sourcePath)
        return FileManager.default.fileExists(atPath: source.path) ? source : URL(fileURLWithPath: state.path)
    }
}

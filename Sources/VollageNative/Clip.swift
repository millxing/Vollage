import AVFoundation
import Observation
import CoreImage
import ImageIO

@Observable final class Clip: Identifiable {
    var state: VideoState {
        didSet {
            if state.effects != oldValue.effects { pngLoop?.update(for: state.effectStack) }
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
        let decoderRate: Float = pngLoop != nil ? 0 : rate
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
    var playbackPosition: Double { pngLoop?.position ?? player.currentTime().seconds }

    func seek(to time: Double) {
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
            var frame = CIImage(cvPixelBuffer: pixel)
            if let t = state.orientation, t.count == 6 {
                // Track display matrices use top-left coordinates; Core Image uses bottom-left.
                let flip = CGAffineTransform(scaleX: 1, y: -1)
                let transform = CGAffineTransform(a: t[0], b: t[1], c: t[2], d: t[3], tx: t[4], ty: t[5])
                frame = frame.transformed(by: flip).transformed(by: transform).transformed(by: flip)
            }
            let shownTime = pngLoop?.sampleTime
                ?? (displayTime.seconds.isFinite ? displayTime.seconds : 0)
            updateSampleTime(shownTime)
            lastImage = frame
        }
        return lastImage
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

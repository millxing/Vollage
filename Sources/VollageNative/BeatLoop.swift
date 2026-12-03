import AVFoundation
import CoreImage
import VideoToolbox

/// Plays the whole clip in time with the project clock. One pass through the clip takes `beats` beats.
nonisolated struct BeatLoop: Codable, Equatable, Sendable {
    enum Direction: String, Codable, CaseIterable, Sendable { case forward, backward, pendulum }
    static let lengths: [Double] = [1, 2, 4, 8, 16, 32, 64]

    var beats = 16.0
    var direction = Direction.forward

    var isValid: Bool { Self.lengths.contains(beats) }

    /// Why a synced video holds its frame, or nil when it follows the clock.
    static func holdReason(allPaused: Bool, videoPaused: Bool, clockStopped: Bool) -> String? {
        if allPaused { return "Pause All is on. Click Play All in the toolbar." }
        if videoPaused { return "This video is paused. Click Play Selected." }
        if clockStopped {
            return "Waiting for Live to play. In Live, turn on Start Stop Sync in the Link settings, or turn off Follow Start/Stop in Setup › Project Clock."
        }
        return nil
    }

    /// The clip position at a beat, from 0 (start) up to, but not including, 1 (end).
    /// Pendulum goes forward in one pass and backward in the next.
    func fraction(atBeat beat: Double) -> Double {
        let pass = beat / beats
        let phase = pass - floor(pass)
        let value: Double
        switch direction {
        case .forward: value = phase
        case .backward: value = 1 - phase
        case .pendulum:
            let cycle = pass / 2 - floor(pass / 2)
            value = cycle < 0.5 ? cycle * 2 : 2 - cycle * 2
        }
        return min(max(0, value), 1.0.nextDown)
    }
}

/// Decoded frames of one clip, kept in memory so that any frame shows at once, in any order.
/// H.264 cannot jump to a new frame many times per second, so beat sync cannot use the player.
nonisolated final class BeatFrames: @unchecked Sendable {
    /// Memory for one clip. Frames use 4:2:0 color, 1.5 bytes per pixel.
    static let budget = 768 * 1024 * 1024
    static let maximumSide = 1920.0
    /// The canvas shows 30 frames per second, so a pass never needs more frames than this.
    static let displayRate = 30.0

    private let buffers: [CVPixelBuffer]
    /// Presentation time of each frame in seconds, in increasing order.
    let times: [Double]
    /// True when every frame of the clip is in memory.
    let isComplete: Bool
    private let scale: CGAffineTransform

    var count: Int { buffers.count }
    var pixelSize: CGSize {
        buffers.first.map { CGSize(width: CVPixelBufferGetWidth($0), height: CVPixelBufferGetHeight($0)) } ?? .zero
    }

    private init(buffers: [CVPixelBuffer], times: [Double], isComplete: Bool, scale: CGAffineTransform) {
        self.buffers = buffers
        self.times = times
        self.isComplete = isComplete
        self.scale = scale
    }

    /// Frames for one pass at the display rate.
    static func passFrames(_ loop: BeatLoop, tempo: Double) -> Double {
        loop.beats * 60 / max(20, tempo) * displayRate
    }

    /// The frame shown at a clip time, at the size of the original video, and its presentation time.
    func image(at seconds: Double) -> (CIImage, Double) {
        // The last frame that starts at or before the time.
        var low = 0, high = times.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if times[middle] <= seconds { low = middle } else { high = middle - 1 }
        }
        return (CIImage(cvPixelBuffer: buffers[low]).transformed(by: scale), times[low])
    }

    /// Decodes the clip once and keeps `needed` frames spread evenly over it, or every frame if the clip has fewer.
    /// The frame size shrinks if the frames would use more than `budget` bytes.
    @concurrent static func load(url: URL, needed: Int, budget: Int = budget) async throws -> BeatFrames {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VollageError.message("No video to sync in \(url.lastPathComponent).")
        }
        let duration = try await asset.load(.duration).seconds
        let rate = Double(try await track.load(.nominalFrameRate))
        let size = try await track.load(.naturalSize)
        guard duration.isFinite, duration > 0, size.width > 0, size.height > 0 else {
            throw VollageError.message("Cannot read the length or size of \(url.lastPathComponent).")
        }
        let sourceFrames = max(1, Int((duration * (rate > 0 ? rate : 30)).rounded()))
        let count = max(1, min(sourceFrames, needed))
        let keepAll = count == sourceFrames

        let fit = min(1, maximumSide / max(size.width, size.height))
        let fitBudget = (Double(budget) / Double(count) / (size.width * size.height * 1.5)).squareRoot()
        let factor = min(fit, fitBudget)
        // 4:2:0 frames need even sizes.
        let width = max(2, Int(size.width * factor) / 2 * 2)
        let height = max(2, Int(size.height * factor) / 2 * 2)

        let reader = try AVAssetReader(asset: asset)
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: format])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw VollageError.message("Cannot decode \(url.lastPathComponent).") }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? VollageError.message("Cannot decode \(url.lastPathComponent).")
        }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var transfer: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer) == noErr, let transfer else {
            throw VollageError.message("Cannot resize video frames.")
        }
        defer { VTPixelTransferSessionInvalidate(transfer) }
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]

        var buffers: [CVPixelBuffer] = []
        var times: [Double] = []
        var nextSlot = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let source = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard time.isFinite else { continue }
            if !keepAll {
                // Keep the first frame in each of `count` equal parts of the clip.
                let slot = Int(max(0, time) / duration * Double(count))
                guard slot >= nextSlot else { continue }
                nextSlot = slot + 1
            }
            var copy: CVPixelBuffer?
            guard CVPixelBufferCreate(nil, width, height, format, attributes as CFDictionary, &copy) == kCVReturnSuccess, let copy,
                  VTPixelTransferSessionTransferImage(transfer, from: source, to: copy) == noErr else {
                throw VollageError.message("Cannot copy video frames.")
            }
            // Keep the color description, so Core Image converts the colors as the player does.
            CVBufferPropagateAttachments(source, copy)
            buffers.append(copy)
            times.append(time)
        }
        guard reader.status == .completed, !buffers.isEmpty else {
            throw reader.error ?? VollageError.message("Cannot decode \(url.lastPathComponent).")
        }
        // Show frames at the original video size, so orientation and fitting work as for normal playback.
        let scale = CGAffineTransform(scaleX: size.width / CGFloat(width), y: size.height / CGFloat(height))
        return BeatFrames(buffers: buffers, times: times, isComplete: keepAll, scale: scale)
    }
}

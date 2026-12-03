import Foundation
import FrameShiftEffects

/// Playback time for a still picture is independent of the decoder and its queue of movies.
struct PNGEffectLoop {
    private(set) var duration = Double(ImageMedia.pngSeconds)
    private var anchorTime = ProcessInfo.processInfo.systemUptime
    private var anchorPosition = 0.0
    private var rate: Float = 0

    var position: Double {
        let elapsed = ProcessInfo.processInfo.systemUptime - anchorTime
        return (anchorPosition + elapsed * Double(rate)).truncatingRemainder(dividingBy: duration)
    }

    var sampleTime: Double {
        let fps = Double(ImageMedia.framesPerSecond)
        return floor(position * fps) / fps
    }

    mutating func setRate(_ newRate: Float) {
        guard rate != newRate else { return }
        seek(to: position)
        rate = newRate
    }

    mutating func seek(to seconds: Double) {
        anchorPosition = min(max(0, seconds), duration.nextDown)
        anchorTime = ProcessInfo.processInfo.systemUptime
    }

    mutating func update(for effects: [EffectInstance]) {
        let sourceSeconds = Double(ImageMedia.pngSeconds)
        var longest = sourceSeconds
        for effect in effects where effect.isEnabled && effect.value("mix") > 0 {
            let cyclesPerSecond: Double
            switch effect.kind {
            case .displacementMap:
                guard effect.value("amount") > 0, effect.value("source") != 3 else { continue }
                let speed = effect.value("speed")
                // A unit-radius noise orbit travels 2π units in one revolution.
                switch effect.value("source") {
                case 0: cyclesPerSecond = speed / (2 * .pi)
                case 1 where effect.value("axis") != 1: cyclesPerSecond = speed * 4 / (2 * .pi)
                default: cyclesPerSecond = speed
                }
            case .scanlineDistortion:
                guard effect.value("amount") > 0 else { continue }
                cyclesPerSecond = effect.value("speed") / (effect.value("pattern") == 1 ? 2 * .pi : 1)
            case .temporalKaleidoscope:
                cyclesPerSecond = effect.value("spin") / .pi
            case .timeDisplacement:
                guard effect.value("map") == 0 else { continue }
                cyclesPerSecond = effect.value("speed") / (2 * .pi)
            default: continue
            }
            if cyclesPerSecond > 0 { longest = max(longest, 1 / cyclesPerSecond) }
        }
        // Keep very slow settings practical to scrub. The shaders close their paths at this boundary.
        let newDuration = sourceSeconds * ceil(min(120, longest) / sourceSeconds)
        guard newDuration != duration else { return }
        let current = position
        duration = newDuration
        seek(to: current.truncatingRemainder(dividingBy: duration))
    }
}

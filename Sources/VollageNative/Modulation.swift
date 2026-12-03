import Foundation
import FrameShiftEffects

nonisolated struct ClipLFO: Codable, Equatable, Identifiable, Sendable {
    enum Shape: String, Codable, CaseIterable { case sine, triangle }
    enum Timing: String, Codable { case clipLoop, projectBeat }

    var id = UUID()
    var shape = Shape.sine
    var timing: Timing
    var cycles = 1
    var beats = 4.0
    static let periods = [0.25, 0.5, 1, 2, 4, 8, 16, 32, 64]

    func sample(time: Double, duration: Double, beat: Double) -> Double {
        let position = timing == .projectBeat ? beat / beats : (duration > 0 ? time / duration * Double(cycles) : 0)
        let phase = position - floor(position)
        switch shape {
        case .sine: return sin(2 * .pi * phase)
        case .triangle: return 1 - 4 * abs((phase + 0.25).truncatingRemainder(dividingBy: 1) - 0.5)
        }
    }
}

nonisolated struct LFORoute: Codable, Equatable, Sendable {
    var source: UUID
    var effect: UUID
    var parameter: String
    var depth = 0.25
}

/// A MIDI Control Change that drives one effect setting.
nonisolated struct CCRoute: Codable, Equatable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable {
        /// CC 0 gives the lowest value of the setting and CC 127 the highest. The slider value is not used.
        case fullRange
        /// CC 64 keeps the slider value. Lower and higher values move it down and up, like an LFO.
        case aroundBase
    }
    /// 1–16. nil accepts any channel.
    var channel: Int?
    /// 0–119. CC 120–127 are channel mode messages.
    var controller: Int
    var effect: UUID
    var parameter: String
    var mode = Mode.fullRange
    /// −1…1. Used only in aroundBase mode.
    var depth = 1.0

    var title: String { "CC \(controller)" + (channel.map { " · Ch \($0)" } ?? "") }

    /// The setting value for a CC level (0…1). EffectInstance.set clamps it to the range.
    func apply(level: Double, base: Double, range: ClosedRange<Double>) -> Double {
        let span = range.upperBound - range.lowerBound
        switch mode {
        case .fullRange:
            return range.lowerBound + level * span
        case .aroundBase:
            let amount = min(1, max(-1, (level * 127 - 64) / 63))
            return base + amount * depth * span
        }
    }
}

nonisolated struct Modulation: Codable, Equatable, Sendable {
    var sources: [ClipLFO] = []
    var routes: [LFORoute] = []
    /// Optional, so projects saved before MIDI CC support decode with no custom code.
    var ccRoutes: [CCRoute]?

    var controllers: [CCRoute] { ccRoutes ?? [] }
    var isEmpty: Bool { sources.isEmpty && controllers.isEmpty }
    /// nil when nothing is left, so a clip with no modulation saves exactly as before.
    var normalized: Modulation? {
        guard !isEmpty else { return nil }
        var value = self
        if value.ccRoutes?.isEmpty == true { value.ccRoutes = nil }
        return value
    }

    func validate(stack: [EffectInstance]) throws {
        let ids = Set(sources.map(\.id))
        guard ids.count == sources.count, sources.allSatisfy({ (1...16).contains($0.cycles) && ClipLFO.periods.contains($0.beats) }) else {
            throw VollageError.message("Invalid LFO settings.")
        }
        var destinations: [UUID: Set<String>] = [:]
        for route in routes {
            guard ids.contains(route.source), (-1...1).contains(route.depth),
                  stack.first(where: { $0.id == route.effect })?.kind.spec(route.parameter)?.isInteger == false,
                  destinations[route.effect, default: []].insert(route.parameter).inserted else {
                throw VollageError.message("Invalid LFO assignment.")
            }
        }
        // One setting has one source: an LFO or a CC, not both.
        for route in controllers {
            guard (0...119).contains(route.controller), route.channel.map({ (1...16).contains($0) }) ?? true,
                  (-1...1).contains(route.depth),
                  stack.first(where: { $0.id == route.effect })?.kind.spec(route.parameter)?.isInteger == false,
                  destinations[route.effect, default: []].insert(route.parameter).inserted else {
                throw VollageError.message("Invalid MIDI CC assignment.")
            }
        }
    }

    func resolve(_ effects: [EffectInstance], time: Double, duration: Double, beat: Double, cc: CCValues = .empty) -> [EffectInstance] {
        var result = effects
        for route in routes {
            guard let index = result.firstIndex(where: { $0.id == route.effect }),
                  let source = sources.first(where: { $0.id == route.source }),
                  let spec = result[index].kind.spec(route.parameter) else { continue }
            let amount = source.sample(time: time, duration: duration, beat: beat) * route.depth
            let base = result[index].value(spec.key)
            result[index].set(spec.key, base + amount * (spec.range.upperBound - spec.range.lowerBound))
        }
        for route in controllers {
            // Before the first message arrives, the setting keeps its slider value.
            guard let index = result.firstIndex(where: { $0.id == route.effect }),
                  let spec = result[index].kind.spec(route.parameter),
                  let level = cc.level(channel: route.channel, controller: route.controller) else { continue }
            result[index].set(spec.key, route.apply(level: level, base: result[index].value(spec.key), range: spec.range))
        }
        return result
    }
}

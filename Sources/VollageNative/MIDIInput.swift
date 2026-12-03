import CoreMIDI
import Foundation
import Observation
import Synchronization

nonisolated enum CCSmoothing: String, CaseIterable, Identifiable, Sendable {
    case off, low, high
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "Off"
        case .low: "Low"
        case .high: "High"
        }
    }
    /// Seconds for the smoothed value to move about two thirds of the way to a new value.
    var timeConstant: Double {
        switch self {
        case .off: 0
        case .low: 0.06
        case .high: 0.2
        }
    }
}

nonisolated struct CCMessage: Equatable, Sendable {
    var channel: Int
    var controller: Int
    var value: Int
    var time: Double
    var sequence: Int
}

/// The CC levels (0…1) that one canvas tick applies.
nonisolated struct CCValues: Sendable {
    static let empty = CCValues()
    fileprivate(set) var levels: [Int: (level: Double, time: Double)] = [:]

    static func index(channel: Int, controller: Int) -> Int { (channel - 1) * 128 + controller }

    init() {}
    /// Fixed levels for checks. Keys are (channel, controller).
    init(_ values: [(channel: Int, controller: Int, value: Int)]) {
        for (order, item) in values.enumerated() {
            levels[Self.index(channel: item.channel, controller: item.controller)] = (Double(item.value) / 127, Double(order))
        }
    }

    /// With no channel, the most recent value of the controller on any channel.
    func level(channel: Int?, controller: Int) -> Double? {
        if let channel { return levels[Self.index(channel: channel, controller: controller)]?.level }
        var best: (level: Double, time: Double)?
        for channel in 1...16 {
            if let entry = levels[Self.index(channel: channel, controller: controller)], entry.time > best?.time ?? -.infinity {
                best = entry
            }
        }
        return best?.level
    }
}

/// Latest CC values, written by the CoreMIDI thread and read by every canvas window.
nonisolated final class CCStore: Sendable {
    private struct Entry { var raw: Int; var level: Double; var time: Double }
    private struct State {
        var entries: [Int: Entry] = [:]
        var advanced: Double?
        var last: CCMessage?
        var sequence = 0
        var smoothing = CCSmoothing.low
    }
    private let state = Mutex(State())

    var smoothing: CCSmoothing {
        get { state.withLock { $0.smoothing } }
        set { state.withLock { $0.smoothing = newValue } }
    }

    func receive(channel: Int, controller: Int, value: Int, time: Double) {
        guard (1...16).contains(channel), (0...119).contains(controller), (0...127).contains(value) else { return }
        state.withLock { state in
            state.sequence += 1
            let key = CCValues.index(channel: channel, controller: controller)
            if var entry = state.entries[key] {
                entry.raw = value
                entry.time = time
                state.entries[key] = entry
            } else {
                // The first value applies at once. A glide from zero would look like a jump.
                state.entries[key] = Entry(raw: value, level: Double(value) / 127, time: time)
            }
            state.last = CCMessage(channel: channel, controller: controller, value: value, time: time, sequence: state.sequence)
        }
    }

    /// Moves the smoothed levels forward to `now` and returns them.
    /// The filter uses elapsed time, so two windows that read in the same tick do not smooth twice as fast.
    func snapshot(now: Double) -> CCValues {
        state.withLock { state in
            let elapsed = max(0, now - (state.advanced ?? now))
            state.advanced = max(now, state.advanced ?? now)
            let constant = state.smoothing.timeConstant
            let step = constant > 0 ? 1 - exp(-elapsed / constant) : 1
            var values = CCValues()
            for (key, var entry) in state.entries {
                entry.level += (Double(entry.raw) / 127 - entry.level) * step
                state.entries[key] = entry
                values.levels[key] = (entry.level, entry.time)
            }
            return values
        }
    }

    /// The last received 7-bit value, with no smoothing. Reading it does not move the filter.
    func raw(channel: Int?, controller: Int) -> Int? {
        state.withLock { state in
            let channels = channel.map { [$0] } ?? Array(1...16)
            return channels.compactMap { state.entries[CCValues.index(channel: $0, controller: controller)] }
                .max { $0.time < $1.time }?.raw
        }
    }

    func lastMessage() -> CCMessage? { state.withLock { $0.last } }

    func reset() { state.withLock { $0 = State(smoothing: $0.smoothing) } }

    /// Reads MIDI 1.0 Control Change messages from a Universal MIDI Packet list.
    static func parse(_ list: UnsafePointer<MIDIEventList>, into store: CCStore) {
        let now = ProcessInfo.processInfo.systemUptime
        // Words in each UMP message, by message type (the top four bits).
        let sizes = [1, 1, 1, 2, 2, 4, 1, 1, 2, 2, 2, 3, 3, 4, 4, 4]
        for packet in list.unsafeSequence() {
            let count = Int(packet.pointee.wordCount)
            withUnsafeBytes(of: packet.pointee.words) { bytes in
                let available = min(count, bytes.count / 4)
                var index = 0
                while index < available {
                    let word = bytes.load(fromByteOffset: index * 4, as: UInt32.self)
                    let type = Int(word >> 28)
                    if type == 2, (word >> 20) & 0xF == 0xB {
                        store.receive(channel: Int((word >> 16) & 0xF) + 1, controller: Int((word >> 8) & 0x7F),
                                      value: Int(word & 0x7F), time: now)
                    }
                    index += sizes[type]
                }
            }
        }
    }
}

/// One CoreMIDI connection for the whole app. Every window reads the same CC values.
@Observable
final class MIDIInput {
    struct Source: Identifiable, Hashable {
        let id: Int32
        let name: String
        let endpoint: MIDIEndpointRef
    }

    static let shared = MIDIInput(defaults: ProcessInfo.processInfo.environment["VOLLAGE_TEST_MEDIA"] == nil
        && !CommandLine.arguments.contains("--midi-selftest") ? .standard : UserDefaults(suiteName: "com.vollage.native.midi-tests")!)

    @ObservationIgnored let store = CCStore()
    private(set) var sources: [Source] = []
    private(set) var listening: [Source] = []
    private(set) var failure: String?
    private(set) var savedName: String?
    /// The unique ID of the selected MIDI input. With nil, Vollage listens to no input.
    var selection: Int32? {
        didSet {
            // Values from the old input must not move effect settings.
            if selection != oldValue { store.reset() }
            save(); connect()
        }
    }
    var smoothing: CCSmoothing {
        didSet { store.smoothing = smoothing; defaults.set(smoothing.rawValue, forKey: "midi.smoothing") }
    }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var client = MIDIClientRef()
    @ObservationIgnored private var port = MIDIPortRef()
    @ObservationIgnored private var connected: [MIDIEndpointRef] = []

    init(defaults: UserDefaults) {
        self.defaults = defaults
        selection = defaults.string(forKey: "midi.input").flatMap { Int32($0) }
        savedName = defaults.string(forKey: "midi.inputName")
        smoothing = CCSmoothing(rawValue: defaults.string(forKey: "midi.smoothing") ?? "") ?? .low
        store.smoothing = smoothing
        start()
    }

    func snapshot(now: Double) -> CCValues { store.snapshot(now: now) }

    var summary: String {
        if let failure { return failure }
        if let source = listening.first { return "Listening to \(source.name)." }
        if selection != nil { return "\(savedName ?? "The selected input") is not connected." }
        return sources.isEmpty ? "No MIDI inputs found. Turn on the IAC Driver in Audio MIDI Setup." : "No MIDI input selected."
    }

    /// Finds the inputs again and connects to the chosen ones. CoreMIDI calls this when the setup changes.
    func connect() {
        guard client != 0, port != 0 else { return }
        for endpoint in connected { MIDIPortDisconnectSource(port, endpoint) }
        connected = []
        sources = (0..<MIDIGetNumberOfSources()).compactMap { Self.describe(MIDIGetSource($0)) }
        let targets = sources.filter { $0.id == selection }
        for target in targets where MIDIPortConnectSource(port, target.endpoint, nil) == noErr {
            connected.append(target.endpoint)
        }
        listening = targets.filter { connected.contains($0.endpoint) }
        if let name = listening.first?.name, name != savedName {
            savedName = name
            defaults.set(name, forKey: "midi.inputName")
        }
    }

    private func save() {
        guard let selection else {
            savedName = nil
            defaults.removeObject(forKey: "midi.input")
            defaults.removeObject(forKey: "midi.inputName")
            return
        }
        defaults.set(String(selection), forKey: "midi.input")
        savedName = sources.first { $0.id == selection }?.name ?? savedName
        defaults.set(savedName, forKey: "midi.inputName")
    }

    private func start() {
        var client = MIDIClientRef()
        let status = MIDIClientCreateWithBlock("Vollage" as CFString, &client) { @Sendable [weak self] _ in
            Task { @MainActor in self?.connect() }
        }
        guard status == noErr else { failure = "MIDI is not available (error \(status))."; return }
        let (portStatus, port) = Self.makePort(client: client, store: store)
        guard portStatus == noErr else { failure = "MIDI input is not available (error \(portStatus))."; return }
        self.client = client
        self.port = port
        connect()
    }

    // The receive block runs on a CoreMIDI thread. It must not inherit main-actor isolation.
    nonisolated private static func makePort(client: MIDIClientRef, store: CCStore) -> (OSStatus, MIDIPortRef) {
        var port = MIDIPortRef()
        let status = MIDIInputPortCreateWithProtocol(client, "Vollage CC" as CFString, ._1_0, &port) { @Sendable list, _ in
            CCStore.parse(list, into: store)
        }
        return (status, port)
    }

    nonisolated private static func describe(_ endpoint: MIDIEndpointRef) -> Source? {
        guard endpoint != 0 else { return nil }
        var id: Int32 = 0
        guard MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &id) == noErr else { return nil }
        let name = string(endpoint, kMIDIPropertyDisplayName) ?? string(endpoint, kMIDIPropertyName) ?? "MIDI input"
        return Source(id: id, name: name, endpoint: endpoint)
    }

    nonisolated private static func string(_ object: MIDIObjectRef, _ key: CFString) -> String? {
        var value: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(object, key, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

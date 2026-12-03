import SwiftUI

/// MIDI input settings. They apply to all windows and are not saved in projects.
struct MIDISettingsSection: View {
    @Bindable private var midi = MIDIInput.shared

    var body: some View {
        Section {
            Picker("Input", selection: $midi.selection) {
                Text("None").tag(Int32?.none)
                if !midi.sources.isEmpty { Divider() }
                ForEach(midi.sources) { source in
                    Text(source.name).tag(Int32?.some(source.id))
                }
                if let id = midi.selection, !midi.sources.contains(where: { $0.id == id }) {
                    Text("\(midi.savedName ?? "Missing Input") (Not Connected)").tag(Int32?.some(id))
                }
            }
            .help("The MIDI input that sends CC to Vollage, for example IAC Driver Bus 1")
            Picker("Smoothing", selection: $midi.smoothing) {
                ForEach(CCSmoothing.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Smoothing hides the small steps of 7-bit CC values. Turn it off for sharp gates and steps.")
            LabeledContent("Status") { Text(midi.summary).multilineTextAlignment(.trailing) }
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                LabeledContent("Last message") { Text(lastMessage).monospacedDigit() }
            }
        } header: {
            Text("MIDI Control")
        } footer: {
            Text("Effect settings can follow MIDI CC from VCV Rack (Core CV-CC) or Ableton Live. Send to an IAC bus. To turn on the IAC Driver, open Audio MIDI Setup, choose Window › Show MIDI Studio, double-click IAC Driver, and select “Device is online”.")
        }
    }

    private var lastMessage: String {
        guard let message = midi.store.lastMessage() else { return "None yet" }
        let age = max(0, ProcessInfo.processInfo.systemUptime - message.time)
        let when = age < 60 ? "\(age.formatted(.number.precision(.fractionLength(1)))) s ago" : "over a minute ago"
        return "CC \(message.controller) · Ch \(message.channel) · \(message.value) · \(when)"
    }
}

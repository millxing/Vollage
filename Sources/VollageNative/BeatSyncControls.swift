import SwiftUI

/// Playback controls that lock a video's position to the project clock.
struct BeatSyncControls: View {
    let model: CanvasModel
    let clip: Clip

    private var loop: BeatLoop? { clip.state.beatLoop }

    /// Applies to every selected video except still PNGs.
    private func edit(_ change: @escaping (inout BeatLoop?) -> Void) {
        model.edit { target in
            guard !target.isStill else { return }
            change(&target.state.beatLoop)
        }
    }

    var body: some View {
        if !clip.isStill {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Sync to Clock", isOn: Binding(
                    get: { loop != nil },
                    set: { on in edit { $0 = on ? ($0 ?? BeatLoop()) : nil } }
                ))
                .help("Loop the whole video in time with the project clock. Clip sound is off while synced.")
                if let loop {
                    Picker("Length", selection: Binding(get: { loop.beats }, set: { beats in edit { $0?.beats = beats } })) {
                        ForEach(BeatLoop.lengths, id: \.self) { beats in
                            Text("\(Int(beats)) \(beats == 1 ? "beat" : "beats")").tag(beats)
                        }
                    }
                    .help("Beats for one pass through the whole video")
                    Picker("Direction", selection: Binding(get: { loop.direction }, set: { direction in edit { $0?.direction = direction } })) {
                        Text("Forward").tag(BeatLoop.Direction.forward)
                        Text("Backward").tag(BeatLoop.Direction.backward)
                        Text("Pendulum").tag(BeatLoop.Direction.pendulum)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("Direction")
                    .help("Pendulum plays forward in one pass and backward in the next.")
                    status(loop)
                }
            }
        }
    }

    @ViewBuilder private func status(_ loop: BeatLoop) -> some View {
        switch clip.beatStatus {
        case .preparing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Preparing frames…").foregroundStyle(.secondary)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
        case .off, .ready:
            if let reason = BeatLoop.holdReason(allPaused: model.paused, videoPaused: clip.state.paused, clockStopped: model.clock.isStopped) {
                Label(reason, systemImage: "pause.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                passText(loop)
            }
        }
    }

    private func passText(_ loop: BeatLoop) -> some View {
        let seconds = loop.beats * 60 / max(20, model.clock.tempo)
        return Text("One pass: \(seconds, specifier: "%.1f") s at \(model.clock.tempo, specifier: "%.0f") BPM. Sound off.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .help("Set the tempo or Ableton Link in Setup › Project Clock.")
    }
}

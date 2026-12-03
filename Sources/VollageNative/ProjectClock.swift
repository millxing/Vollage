import Foundation
import AbletonLink
import Observation

nonisolated struct ClockSettings: Equatable, Codable, Sendable {
    enum Source: String, Codable { case internalClock, link }
    var source = Source.internalClock
    var bpm = 120.0
    var followStartStop = false
}

// Each project owns its Link peer. Internal mode never opens a network connection.
private final class LinkPeer {
    let handle: abl_link
    let session = abl_link_create_session_state()
    init(bpm: Double) {
        handle = abl_link_create(bpm)
        abl_link_enable(handle, true)
    }
    isolated deinit {
        abl_link_destroy_session_state(session)
        abl_link_destroy(handle)
    }
}

@Observable final class ProjectClock {
    private var peer: LinkPeer?
    private var lastTime: Double?
    private var previousBPM = 120.0
    @ObservationIgnored private(set) var beat = 0.0
    private var stopTime: UInt64?
    private(set) var peerCount = 0
    private(set) var tempo = 120.0
    /// True while Follow Start/Stop holds the beat because the Link transport is stopped.
    private(set) var isStopped = false

    private func setStopped(_ value: Bool) {
        // Set only on change, so views that read it do not update on every tick.
        if isStopped != value { isStopped = value }
    }

    func sample(_ settings: ClockSettings, now: Double) -> Double {
        defer { lastTime = now; previousBPM = settings.bpm }
        if settings.source == .internalClock {
            peer = nil
            stopTime = nil
            setStopped(false)
            peerCount = 0
            tempo = settings.bpm
            if let lastTime { beat += (now - lastTime) * previousBPM / 60 }
            return beat
        }

        if peer == nil { peer = LinkPeer(bpm: settings.bpm) }
        guard let peer else { return beat }
        if abl_link_is_start_stop_sync_enabled(peer.handle) != settings.followStartStop {
            abl_link_enable_start_stop_sync(peer.handle, settings.followStartStop)
        }
        abl_link_capture_app_session_state(peer.handle, peer.session)
        let micros = abl_link_clock_micros(peer.handle)
        peerCount = Int(abl_link_num_peers(peer.handle))
        tempo = abl_link_tempo(peer.session)
        let transition = abl_link_time_for_is_playing(peer.session)
        let playing = abl_link_is_playing(peer.session)
        // A peer can schedule a future launch while our transport is stopped.
        if settings.followStartStop && playing && transition > micros && stopTime != nil { setStopped(true); return beat }
        if settings.followStartStop && !playing && transition <= micros {
            if stopTime != transition {
                if transition > 0 { beat = abl_link_beat_at_time(peer.session, Int64(transition), 4) }
                stopTime = transition
            }
            setStopped(true)
        } else {
            stopTime = nil
            setStopped(false)
            beat = abl_link_beat_at_time(peer.session, micros, 4)
        }
        return beat
    }
}

#if os(iOS)
import AVFoundation
import SwiftUI
import UIKit

/// Resumes playback when headphones, a Bluetooth headset or a car stereo
/// becomes the audio output.
///
/// iOS never wakes a suspended app for a Bluetooth connection, so this covers
/// three moments the app can actually see:
/// 1. cold launch while such a device is connected (a Shortcuts "Bluetooth
///    connected → Open Coda" automation lands here);
/// 2. returning to the foreground after a new device appeared in the meantime;
/// 3. a `.newDeviceAvailable` route change while the app is still running.
///
/// Returning to an app you paused yourself, with the same headphones still on,
/// does not restart it.
@MainActor
final class HeadphoneAutoPlay {
    static let shared = HeadphoneAutoPlay()

    /// Outputs that count as "headphones". Built-in speaker, AirPlay and HDMI do not.
    static let headphonePorts: Set<AVAudioSession.Port> = [
        .bluetoothA2DP, .bluetoothLE, .bluetoothHFP,
        .headphones, .usbAudio, .carAudio,
    ]

    /// True once the account has bootstrapped and the restored queue can stream.
    private(set) var isReady = false
    private var observers: [NSObjectProtocol] = []
    private var outputsWhenBackgrounded: Set<String>?
    private var pending: Task<Void, Never>?

    private init() {}

    static func headphoneOutputs() -> Set<String> {
        Set(AVAudioSession.sharedInstance().currentRoute.outputs
            .filter { headphonePorts.contains($0.portType) }
            .map(\.uid))
    }

    /// Call once, after `AccountStore.bootstrap()`.
    func start() {
        guard !isReady else { return }
        isReady = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(), queue: .main
        ) { note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let raw,
                      AVAudioSession.RouteChangeReason(rawValue: raw) == .newDeviceAvailable else { return }
                HeadphoneAutoPlay.shared.trigger()
            }
        })
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                HeadphoneAutoPlay.shared.outputsWhenBackgrounded = HeadphoneAutoPlay.headphoneOutputs()
            }
        })
        observers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                let me = HeadphoneAutoPlay.shared
                let before = me.outputsWhenBackgrounded ?? []
                me.outputsWhenBackgrounded = nil
                // Only a device that arrived while we were away counts.
                guard !HeadphoneAutoPlay.headphoneOutputs().subtracting(before).isEmpty else { return }
                me.trigger()
            }
        })
        // Cold launch with headphones / the car already connected.
        if !Self.headphoneOutputs().isEmpty { trigger() }
    }

    private func trigger() {
        guard SettingsManager.shared.autoPlayOnHeadphones else { return }
        pending?.cancel()
        pending = Task { @MainActor in
            // A car often reports hands-free first and switches to A2DP a moment later.
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled,
                  SettingsManager.shared.autoPlayOnHeadphones,
                  !HeadphoneAutoPlay.headphoneOutputs().isEmpty else { return }
            PlayerService.shared.resumeIfPaused()
        }
    }
}

/// Several triggers (launch, route change, coda://play) can land together.
@MainActor private var lastAutoResume: ContinuousClock.Instant?

extension HeadphoneAutoPlay {
    /// True for a few seconds after Coda resumed on its own.
    static var recentlyAutoResumed: Bool {
        guard let last = lastAutoResume else { return false }
        return last.duration(to: .now) < .seconds(5)
    }
}

extension PlayerService {
    /// Starts the current (or restored) track from where it stopped; no-op when already playing.
    func resumeIfPaused() {
        guard !isPlaying, currentTrack != nil else { return }
        // A restored track resolves its stream first; a second toggle meanwhile would pause it.
        if let last = lastAutoResume, last.duration(to: .now) < .seconds(4) { return }
        lastAutoResume = .now
        PlaybackLog.shared.add("自动恢复播放：\(currentTrack?.name ?? "")")
        togglePlayPause()
    }
}

/// `coda://` links, for Shortcuts ("Open URL") and the home screen.
///
/// coda://play  coda://pause  coda://toggle  coda://next  coda://previous
/// coda://car   (open car mode)      coda://nas   (save the current song to the NAS)
@MainActor
enum CodaURLCommand {
    static func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "coda" else { return }
        let command = (url.host ?? url.path).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        Task { @MainActor in
            // A link can cold-launch the app; wait for the account to come up.
            for _ in 0..<40 where !HeadphoneAutoPlay.shared.isReady {
                try? await Task.sleep(for: .milliseconds(200))
            }
            let player = PlayerService.shared
            switch command {
            case "play": player.resumeIfPaused()
            case "pause": if player.isPlaying { player.pause() }
            case "toggle": player.togglePlayPause()
            case "next": player.next()
            case "previous", "prev": player.previous()
            case "car": CarModeController.shared.open()
            case "nas": await NASUploader.shared.saveCurrentTrack()
            default: break
            }
        }
    }
}
#endif

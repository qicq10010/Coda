#if os(iOS) && canImport(ActivityKit)
import ActivityKit
import Combine
import SwiftUI
import UIKit

/// Drives the lyrics Live Activity (Dynamic Island and lock screen) from the
/// player: starts it when playback starts in the foreground, pushes one update
/// per lyric line (plus play/pause and track changes), and ends it when nothing
/// is playing for a while. Updates are local; no push server is involved.
@available(iOS 16.1, *)
@MainActor
final class LyricsActivityController {
    static let shared = LyricsActivityController()

    private var activity: Activity<CodaLyricsAttributes>?
    private var cancellables: Set<AnyCancellable> = []
    private var pendingUpdate: Task<Void, Never>?
    private var pausedEnd: Task<Void, Never>?
    private var lastState: CodaLyricsAttributes.ContentState?
    private var started = false

    /// Paused this long, the activity goes away.
    private static let pausedLifetime: Duration = .seconds(15 * 60)

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        // Activities left over from an earlier run show stale lyrics.
        for old in Activity<CodaLyricsAttributes>.activities {
            Task { await Self.end(old) }
        }
        let player = PlayerService.shared
        let settings = SettingsManager.shared
        let changes: [AnyPublisher<Void, Never>] = [
            player.$currentTrack.map { _ in () }.eraseToAnyPublisher(),
            player.$isPlaying.map { _ in () }.eraseToAnyPublisher(),
            player.$lyrics.map { _ in () }.eraseToAnyPublisher(),
            player.$lyricsSourceLoading.map { _ in () }.eraseToAnyPublisher(),
            player.lyricsCursor.$activeIndex.map { _ in () }.eraseToAnyPublisher(),
            settings.$liveActivityLyrics.map { _ in () }.eraseToAnyPublisher(),
            settings.$showLyricsTranslation.map { _ in () }.eraseToAnyPublisher(),
            // Seeks: the clock is checked every few seconds for a jump.
            player.clock.$progress
                .throttle(for: .seconds(3), scheduler: RunLoop.main, latest: true)
                .map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes)
            .sink { [weak self] in self?.scheduleUpdate() }
            .store(in: &cancellables)
        // Activities can only be started in the foreground.
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.scheduleUpdate() }
            .store(in: &cancellables)
    }

    private func scheduleUpdate() {
        // A sync already in flight must not be cancelled: cancelling the task
        // that awaits `activity.update` can drop the update while `lastState`
        // already holds the new song, which left the previous song's lyrics on
        // screen. Instead, ask for one more pass once it finishes.
        if syncing {
            needsAnotherSync = true
            return
        }
        pendingUpdate?.cancel()
        pendingUpdate = Task { @MainActor [weak self] in
            // Several publishers fire together on a track change.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.syncing = true
            repeat {
                self.needsAnotherSync = false
                await self.sync()
            } while self.needsAnotherSync
            self.syncing = false
        }
    }

    private var syncing = false
    private var needsAnotherSync = false
    private var reportedInactive = false

    private func sync() async {
        let player = PlayerService.shared
        guard SettingsManager.shared.liveActivityLyrics,
              ActivityAuthorizationInfo().areActivitiesEnabled,
              player.currentTrack != nil else {
            await endCurrent()
            return
        }
        let state = makeState()
        if player.isPlaying {
            pausedEnd?.cancel()
            pausedEnd = nil
        } else if activity != nil, pausedEnd == nil {
            pausedEnd = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.pausedLifetime)
                guard !Task.isCancelled else { return }
                await self?.endCurrent()
            }
        }

        if let activity, activity.activityState == .active {
            // The song's start time is recomputed from the clock on every call, so
            // a raw comparison always differs and every tick became an update.
            // iOS throttles a Live Activity that updates that often, which froze
            // the lyrics. Keep the old timing unless the user actually seeked.
            var next = state
            if let last = lastState, !Self.drifted(state, last) {
                next.songStart = last.songStart
                next.songEnd = last.songEnd
                if state.isPlaying { next.pausedProgress = last.pausedProgress }
            }
            guard next != lastState else { return }
            await Self.update(activity, state: next)
            if next.title != lastState?.title {
                // One line per song: shows whether background updates still go out.
                PlaybackLog.shared.add("灵动岛歌词切换到：\(next.title)")
            }
            lastState = next
            reportedInactive = false
            return
        }
        if let activity, !reportedInactive {
            reportedInactive = true
            PlaybackLog.shared.add("灵动岛歌词已失效（状态：\(String(describing: activity.activityState))），回到 App 后会重新开始")
            self.activity = nil
            lastState = nil
        }
        // Start only while playing and in the foreground (an ActivityKit rule).
        guard player.isPlaying, UIApplication.shared.applicationState == .active else { return }
        do {
            activity = try Self.request(state: state)
            lastState = state
        } catch {
            PlaybackLog.shared.add("灵动岛歌词启动失败：\(error.localizedDescription)")
        }
    }

    private func endCurrent() async {
        pausedEnd?.cancel()
        pausedEnd = nil
        lastState = nil
        guard let activity else { return }
        self.activity = nil
        await Self.end(activity)
    }

    // MARK: - State

    private func makeState() -> CodaLyricsAttributes.ContentState {
        let player = PlayerService.shared
        let track = player.currentTrack
        let lines = player.lyrics?.synchronizedLines ?? []
        var line = ""
        var next = ""
        var translation: String?
        if player.lyrics?.isInstrumental == true {
            line = "纯音乐，请欣赏"
        } else if lines.isEmpty {
            line = player.lyricsSourceLoading ? "歌词加载中…" : (track?.name ?? "")
        } else if let index = player.lyricsCursor.activeIndex, lines.indices.contains(index) {
            let texts = LyricLineDisplay.texts(at: index, in: lines)
            line = texts.current
            next = texts.next
            if SettingsManager.shared.showLyricsTranslation, let text = lines[index].translation, !text.isEmpty {
                translation = text
            }
        } else {
            let upcoming = lines.firstIndex { $0.time > player.lyricsCursor.playbackTime } ?? (lines.count - 1)
            let texts = LyricLineDisplay.texts(at: upcoming, in: lines)
            line = texts.current
            next = texts.next
        }
        let progress = max(0, player.progress)
        let duration = max(player.duration, 0)
        let now = Date()
        let start = now.addingTimeInterval(-progress)
        return CodaLyricsAttributes.ContentState(
            title: track?.name ?? "",
            artist: track?.artistNames ?? "",
            line: line.isEmpty ? "♪" : line,
            nextLine: next,
            translation: translation,
            isPlaying: player.isPlaying,
            songStart: player.isPlaying && duration > 0 ? start : nil,
            songEnd: player.isPlaying && duration > 0 ? start.addingTimeInterval(duration) : nil,
            pausedProgress: duration > 0 ? min(progress / duration, 1) : 0,
            tint: Self.hex(Theme.accent))
    }

    /// A seek moves the song's start time; small clock jitter does not count.
    private static func drifted(_ new: CodaLyricsAttributes.ContentState,
                                _ old: CodaLyricsAttributes.ContentState?) -> Bool {
        guard let old else { return true }
        switch (new.songStart, old.songStart) {
        case let (a?, b?): return abs(a.timeIntervalSince(b)) > 2
        case (nil, nil): return false
        default: return true  // started or stopped
        }
    }

    private static func nonEmpty(after index: Int, in lines: [TimedLyricLine]) -> String {
        lines.dropFirst(index + 1).first { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }?.text ?? ""
    }

    private static func hex(_ color: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#EC4949" }
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    // MARK: - ActivityKit, across 16.1 and 16.2+ APIs

    private static func request(state: CodaLyricsAttributes.ContentState) throws -> Activity<CodaLyricsAttributes> {
        let attributes = CodaLyricsAttributes(appName: "Coda")
        if #available(iOS 16.2, *) {
            return try Activity.request(attributes: attributes,
                                        content: .init(state: state, staleDate: nil),
                                        pushType: nil)
        } else {
            return try Activity.request(attributes: attributes, contentState: state, pushType: nil)
        }
    }

    private static func update(_ activity: Activity<CodaLyricsAttributes>,
                               state: CodaLyricsAttributes.ContentState) async {
        if #available(iOS 16.2, *) {
            await activity.update(.init(state: state, staleDate: nil))
        } else {
            await activity.update(using: state)
        }
    }

    private static func end(_ activity: Activity<CodaLyricsAttributes>) async {
        if #available(iOS 16.2, *) {
            await activity.end(nil, dismissalPolicy: .immediate)
        } else {
            await activity.end(using: nil, dismissalPolicy: .immediate)
        }
    }
}
#endif

#if os(iOS)
import AVFoundation
import SwiftUI
import UIKit

/// A short, local record of why playback stopped or skipped, so a pause that
/// "just happened" can be traced afterwards (Settings → 播放 → 播放日志).
/// Kept in memory and in UserDefaults; never sent anywhere.
@MainActor
final class PlaybackLog: ObservableObject {
    static let shared = PlaybackLog()

    struct Entry: Codable, Identifiable, Hashable {
        var id = UUID()
        let date: Date
        let text: String
    }

    @Published private(set) var entries: [Entry] = []
    private static let key = "extras.playbackLog"
    private static let limit = 300

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let stored = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = stored
        }
    }

    func add(_ text: String) {
        let state = UIApplication.shared.applicationState == .active ? "" : "［后台］"
        entries.append(Entry(date: Date(), text: state + text))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    func clear() {
        entries.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    var plainText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return entries.map { "\(formatter.string(from: $0.date))  \($0.text)" }.joined(separator: "\n")
    }
}

struct PlaybackLogView: View {
    @ObservedObject private var log = PlaybackLog.shared

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    var body: some View {
        List {
            if log.entries.isEmpty {
                Text("暂无记录。播放停止、暂停或跳过时会记在这里。")
                    .foregroundStyle(.secondary)
            }
            ForEach(log.entries.reversed()) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.formatter.string(from: entry.date))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(entry.text)
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("播放日志")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    UIPasteboard.general.string = log.plainText
                    ToastCenter.shared.show("已复制 \(log.entries.count) 条记录")
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .accessibilityLabel("复制日志")
                Button(role: .destructive) {
                    log.clear()
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("清空日志")
            }
        }
    }
}

/// Plays silence while the next song is still being looked for in the
/// background. iOS suspends a background audio app a few seconds after its
/// audio stops, and finding a replacement stream for an unplayable song can
/// take much longer than that (each source has its own timeout), so without
/// this a chain of skips ends with the app frozen, which looks like a pause.
@MainActor
final class BackgroundKeepAlive {
    static let shared = BackgroundKeepAlive()

    private var player: AVAudioPlayer?
    private var safetyStop: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    /// Set while a song is being resolved during playback.
    private var wanted = false

    private init() {
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { BackgroundKeepAlive.shared.refresh() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { BackgroundKeepAlive.shared.stopPlayer() }
        })
    }

    /// The player started looking for a stream while it should be playing.
    func resolving() {
        wanted = true
        refresh()
    }

    /// Real audio is playing, or playback stopped: silence is no longer needed.
    func done() {
        wanted = false
        stopPlayer()
    }

    private func refresh() {
        guard wanted, UIApplication.shared.applicationState != .active else { return }
        if player?.isPlaying == true { return }
        if player == nil { player = try? AVAudioPlayer(data: Self.silentWAV()) }
        player?.numberOfLoops = -1
        player?.volume = 0
        if player?.play() == true {
            PlaybackLog.shared.add("后台寻找可播放的歌，保持运行")
        }
        // Never longer than two minutes, whatever happens.
        safetyStop?.cancel()
        safetyStop = Task { @MainActor in
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled else { return }
            BackgroundKeepAlive.shared.done()
        }
    }

    private func stopPlayer() {
        safetyStop?.cancel()
        safetyStop = nil
        if player?.isPlaying == true { player?.stop() }
    }

    /// One second of 8 kHz, 16-bit mono silence.
    private static func silentWAV() -> Data {
        let sampleRate: UInt32 = 8000
        let samples = Data(count: Int(sampleRate) * 2)
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + samples.count))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(sampleRate); append(sampleRate * 2); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(samples.count))
        data.append(samples)
        return data
    }
}
#endif

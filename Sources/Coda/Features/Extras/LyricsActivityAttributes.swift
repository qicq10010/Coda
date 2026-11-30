#if os(iOS) && canImport(ActivityKit)
import ActivityKit
import Foundation

/// The lyrics Live Activity (Dynamic Island and lock screen). This one file is
/// compiled into both the app (CodaCore) and the widget extension
/// (ios/CodaLyricsWidget), so both sides agree on the type and its encoding.
@available(iOS 16.1, *)
struct CodaLyricsAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        /// The line being sung, or a status such as "暂无歌词".
        var line: String
        var nextLine: String
        var translation: String?
        var isPlaying: Bool
        /// Wall-clock span of the song while playing, so the widget can draw
        /// a moving progress bar without an update every second.
        var songStart: Date?
        var songEnd: Date?
        /// 0...1 while paused.
        var pausedProgress: Double
        /// "#RRGGBB" of the current theme accent.
        var tint: String
    }

    var appName: String
}
#endif

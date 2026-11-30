import ActivityKit
import SwiftUI
import WidgetKit

@main
struct CodaLyricsWidgetBundle: WidgetBundle {
    var body: some Widget {
        CodaLyricsLiveActivity()
    }
}

struct CodaLyricsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CodaLyricsAttributes.self) { context in
            LockScreenLyricsView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let tint = Color(hex: state.tint)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: state.isPlaying ? "music.note" : "pause.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(tint)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Image(systemName: "waveform")
                        .font(.title3)
                        .foregroundStyle(state.isPlaying ? tint : .secondary)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(state.artist.isEmpty ? state.title : "\(state.title) · \(state.artist)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        LyricText(text: state.line, size: 19, weight: .bold, color: tint)
                        if let translation = state.translation, !translation.isEmpty {
                            LyricText(text: translation, size: 14, weight: .medium, color: .white.opacity(0.8))
                        }
                        if !state.nextLine.isEmpty {
                            LyricText(text: state.nextLine, size: 14, weight: .medium, color: .white.opacity(0.5))
                        }
                        SongProgress(state: state, tint: tint)
                            .padding(.top, 2)
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: state.isPlaying ? "music.note" : "pause.fill")
                    .foregroundStyle(tint)
            } compactTrailing: {
                LyricText(text: state.line, size: 13, weight: .semibold, color: tint)
                    .frame(maxWidth: 140)
            } minimal: {
                Image(systemName: "music.note")
                    .foregroundStyle(tint)
            }
            .keylineTint(tint)
        }
    }
}

/// One lyric line; it scrolls up into place when the line changes.
private struct LyricText: View {
    let text: String
    let size: CGFloat
    let weight: Font.Weight
    let color: Color

    var body: some View {
        let label = Text(text.isEmpty ? "♪" : text)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        // A new identity per line, so the change animates as a push up.
        label
            .id(text)
            .transition(.push(from: .bottom))
    }
}

private struct SongProgress: View {
    let state: CodaLyricsAttributes.ContentState
    let tint: Color

    var body: some View {
        if state.isPlaying, let start = state.songStart, let end = state.songEnd, end > start {
            ProgressView(timerInterval: start...end, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .tint(tint)
        } else {
            ProgressView(value: min(max(state.pausedProgress, 0), 1))
                .tint(tint)
        }
    }
}

private struct LockScreenLyricsView: View {
    let state: CodaLyricsAttributes.ContentState

    var body: some View {
        let tint = Color(hex: state.tint)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: state.isPlaying ? "music.note" : "pause.fill")
                    .foregroundStyle(tint)
                Text(state.artist.isEmpty ? state.title : "\(state.title) · \(state.artist)")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("Coda")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.5))
            }
            LyricText(text: state.line, size: 20, weight: .bold, color: tint)
            if let translation = state.translation, !translation.isEmpty {
                LyricText(text: translation, size: 15, weight: .medium, color: .white.opacity(0.8))
            }
            if !state.nextLine.isEmpty {
                LyricText(text: state.nextLine, size: 15, weight: .medium, color: .white.opacity(0.5))
            }
            SongProgress(state: state, tint: tint)
        }
        .padding(14)
    }
}

private extension Color {
    init(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        let value = UInt64(text, radix: 16) ?? 0xEC4949
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}

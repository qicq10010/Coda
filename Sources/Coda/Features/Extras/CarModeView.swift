#if os(iOS)
import SwiftUI

/// Shows and hides the car screen. It is an overlay on the main window rather
/// than a modal, so it never fights the now-playing cover for presentation.
@MainActor
final class CarModeController: ObservableObject {
    static let shared = CarModeController()
    @Published private(set) var isPresented = false

    private init() {}

    func open() {
        let player = PlayerService.shared
        guard player.showNowPlaying else {
            withAnimation(.spring(duration: 0.35)) { isPresented = true }
            return
        }
        // Close the player first; the overlay sits underneath its cover.
        player.showNowPlaying = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            withAnimation(.spring(duration: 0.35)) { self.isPresented = true }
        }
    }

    func close() {
        withAnimation(.spring(duration: 0.3)) { isPresented = false }
    }
}

struct CarModeOverlay: View {
    @ObservedObject private var controller = CarModeController.shared

    var body: some View {
        if controller.isPresented {
            CarModeView()
                .transition(.move(edge: .bottom))
                .zIndex(10)
        }
    }
}

/// Big targets, big text, nothing to read twice: for a phone in a car mount.
struct CarModeView: View {
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var cursor = PlayerService.shared.lyricsCursor
    @ObservedObject private var nas = NASUploader.shared
    @EnvironmentObject private var settings: SettingsManager

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let landscape = size.width > size.height
            Group {
                if landscape {
                    landscapeLayout(size: size)
                } else {
                    portraitLayout(size: size)
                }
            }
            // Pin the layout to the screen; nothing inside may grow past it.
            .frame(width: size.width, height: size.height)
        }
        // The blurred cover lives in a background so its scaled-to-fill size
        // can never stretch the layout (that pushed everything off screen).
        .background { background }
        .preferredColorScheme(.dark)
        .accessibilityIdentifier("carMode")
    }

    /// Portrait: everything in one centred column.
    private func portraitLayout(size: CGSize) -> some View {
        let side = min(size.width - 80, size.height * 0.34, 320)
        return VStack(spacing: 0) {
            topBar
            Spacer(minLength: 12)
            artwork(side: side)
            Spacer(minLength: 16)
            trackInfo(alignment: .center)
            lyricLine(alignment: .center)
                .padding(.top, 12)
            Spacer(minLength: 16)
            transportControls(width: size.width - 48, compact: false)
            secondaryControls(compact: false)
                .padding(.top, 20)
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    /// Landscape: cover on the left, text and controls on the right, so the
    /// short screen height only has to fit one column of controls.
    private func landscapeLayout(size: CGSize) -> some View {
        let side = min(size.height - 32, size.width * 0.38, 340)
        let rightWidth = max(size.width - side - 32 - 48, 200)
        return HStack(spacing: 32) {
            artwork(side: side)
                .overlay(alignment: .topLeading) {
                    closeButton(compact: true).padding(10)
                }
            VStack(alignment: .leading, spacing: 0) {
                trackInfo(alignment: .leading)
                lyricLine(alignment: .leading)
                    .padding(.top, 8)
                Spacer(minLength: 8)
                transportControls(width: rightWidth, compact: true)
                secondaryControls(compact: true)
                    .padding(.top, 12)
            }
            .frame(width: rightWidth)
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    // MARK: - Pieces

    private var coverURL: URL? {
        guard let track = player.currentTrack else { return nil }
        return track.album.picUrl?.resizedImageURL(800) ?? track.platformSong?.coverURL
    }

    private var background: some View {
        Color.black
            .overlay {
                CachedAsyncImage(url: coverURL, animated: true) { Color.black }
                    .scaledToFill()
                    .blur(radius: 60)
                    .opacity(0.45)
            }
            .clipped()
            .ignoresSafeArea()
    }

    private func closeButton(compact: Bool) -> some View {
        Button { CarModeController.shared.close() } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: compact ? 20 : 24, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: compact ? 48 : 56, height: compact ? 48 : 56)
                .background(.black.opacity(0.35), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("退出车载模式")
    }

    private var topBar: some View {
        ZStack {
            Label("车载模式", systemImage: "car.fill")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.7))
            HStack {
                closeButton(compact: false)
                Spacer()
            }
        }
    }

    private func artwork(side: CGFloat) -> some View {
        CachedAsyncImage(url: coverURL, animated: true) {
            RoundedRectangle(cornerRadius: 20).fill(.white.opacity(0.1))
                .overlay(Image(systemName: "music.note").font(.system(size: 60)).foregroundStyle(.white.opacity(0.4)))
        }
        .scaledToFill()
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .shadow(radius: 20)
    }

    private func trackInfo(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 6) {
            Text(player.currentTrack?.name ?? "没有正在播放的歌曲")
                .font(.system(size: 30, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(player.currentTrack?.artistNames ?? "")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(alignment == .center ? .center : .leading)
    }

    /// The current lyric line (big) and the next one (small). The cursor's
    /// index counts `synchronizedLines`, which can differ from `lines` when a
    /// source supplies its own timeline.
    private func lyricLine(alignment: HorizontalAlignment) -> some View {
        let lines = player.lyrics?.synchronizedLines ?? []
        let current: Int? = {
            guard let index = cursor.activeIndex, lines.indices.contains(index) else { return nil }
            return index
        }()
        let main: String
        let next: String
        var translation: String?
        var dimmed = false
        if let lyrics = player.lyrics, lyrics.isInstrumental {
            main = "纯音乐，请欣赏"; next = ""; dimmed = true
        } else if lines.isEmpty {
            main = player.lyricsSourceLoading ? "歌词加载中…" : "暂无歌词"
            next = ""
            dimmed = true
        } else if let current {
            let texts = LyricLineDisplay.texts(at: current, in: lines)
            main = texts.current
            next = texts.next
            if settings.showLyricsTranslation, let text = lines[current].translation, !text.isEmpty {
                translation = text
            }
        } else {
            // Before the first line (intro) or between verses: show what comes next.
            let upcoming = lines.firstIndex { $0.time > cursor.playbackTime } ?? (lines.count - 1)
            let texts = LyricLineDisplay.texts(at: upcoming, in: lines)
            main = texts.current
            next = texts.next
            dimmed = true
        }
        let frameAlignment: Alignment = alignment == .center ? .center : .leading
        let textAlignment: TextAlignment = alignment == .center ? .center : .leading
        return VStack(alignment: alignment, spacing: 6) {
            Text(main.isEmpty ? "♪" : main)
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(dimmed ? Color.white.opacity(0.55) : Theme.accent)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
            if let translation {
                Text(translation)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            if !next.isEmpty {
                Text(next)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .multilineTextAlignment(textAlignment)
        .frame(maxWidth: .infinity, alignment: frameAlignment)
        .animation(.easeInOut(duration: 0.25), value: main)
    }

    private static func nextText(after index: Int, in lines: [TimedLyricLine]) -> String {
        lines.dropFirst(index + 1).first { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }?.text ?? ""
    }

    private func transportControls(width: CGFloat, compact: Bool) -> some View {
        // Play button is 1.3× the others; two gaps of 0.25× each.
        let side = min(compact ? 76 : 96, width / 3.8)
        return HStack(spacing: side * 0.25) {
            bigButton("backward.fill", side: side, label: "上一首") { player.previous() }
                .disabled(player.isFMMode)
            bigButton(player.isPlaying ? "pause.fill" : "play.fill", side: side * 1.3,
                      label: player.isPlaying ? "暂停" : "播放", prominent: true) {
                player.togglePlayPause()
            }
            bigButton("forward.fill", side: side, label: "下一首") { player.next() }
        }
        .frame(maxWidth: .infinity, alignment: compact ? .leading : .center)
    }

    private func secondaryControls(compact: Bool) -> some View {
        HStack(spacing: 14) {
            if let track = player.currentTrack {
                let liked = account.isLiked(track.id)
                pillButton(liked ? "heart.fill" : "heart", title: liked ? "已收藏" : "收藏",
                           tint: liked ? .pink : .white, compact: compact) {
                    Task { await account.toggleLike(trackID: track.id) }
                }
                let uploading = nas.uploadingTrackIDs.contains(track.id)
                pillButton(uploading ? "arrow.up.circle.fill" : "externaldrive.badge.plus",
                           title: uploading ? "上传中…" : "存到 NAS", tint: .white, compact: compact) {
                    Task { await NASUploader.shared.saveCurrentTrack() }
                }
                .disabled(uploading)
            }
        }
        .frame(maxWidth: .infinity, alignment: compact ? .leading : .center)
    }

    private func bigButton(_ symbol: String, side: CGFloat, label: String, prominent: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: side * 0.38, weight: .bold))
                .foregroundStyle(prominent ? Color.black : Color.white)
                .frame(width: side, height: side)
                .background(prominent ? Color.white : Color.white.opacity(0.14), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func pillButton(_ symbol: String, title: String, tint: Color, compact: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: compact ? 17 : 19, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(tint)
                .padding(.horizontal, compact ? 18 : 22)
                .frame(height: compact ? 48 : 56)
                .background(.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
#endif

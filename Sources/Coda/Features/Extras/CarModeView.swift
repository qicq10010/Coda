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

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            ZStack {
                background
                VStack(spacing: landscape ? 12 : 24) {
                    topBar
                    if landscape {
                        HStack(spacing: 28) {
                            artwork(side: min(geometry.size.height * 0.5, 260))
                            VStack(alignment: .leading, spacing: 14) {
                                trackInfo(alignment: .leading)
                                lyricLine(alignment: .leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        Spacer(minLength: 0)
                        artwork(side: min(geometry.size.width * 0.62, 300))
                        trackInfo(alignment: .center)
                        lyricLine(alignment: .center)
                        Spacer(minLength: 0)
                    }
                    transportControls(compact: landscape)
                    secondaryControls
                }
                .padding(.horizontal, landscape ? 40 : 24)
                .padding(.vertical, landscape ? 12 : 20)
            }
        }
        .preferredColorScheme(.dark)
        .accessibilityIdentifier("carMode")
    }

    // MARK: - Pieces

    private var coverURL: URL? {
        guard let track = player.currentTrack else { return nil }
        return track.album.picUrl?.resizedImageURL(800) ?? track.platformSong?.coverURL
    }

    private var background: some View {
        ZStack {
            Color.black
            CachedAsyncImage(url: coverURL, animated: true) { Color.black }
                .scaledToFill()
                .blur(radius: 60)
                .opacity(0.45)
        }
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            Button { CarModeController.shared.close() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 26, weight: .bold))
                    .frame(width: 64, height: 64)
                    .background(.white.opacity(0.12), in: Circle())
            }
            .accessibilityLabel("退出车载模式")
            Spacer()
            Label("车载模式", systemImage: "car.fill")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.7))
            Spacer()
            Color.clear.frame(width: 64, height: 64)
        }
        .foregroundStyle(.white)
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
                .font(.system(size: 32, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(player.currentTrack?.artistNames ?? "")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(alignment == .center ? .center : .leading)
    }

    @ViewBuilder
    private func lyricLine(alignment: HorizontalAlignment) -> some View {
        let lines = player.lyrics?.lines ?? []
        let text: String = {
            guard let index = cursor.activeIndex, lines.indices.contains(index) else { return " " }
            return lines[index].text
        }()
        Text(text)
            .font(.system(size: 26, weight: .semibold))
            .foregroundStyle(Theme.accent)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(alignment == .center ? .center : .leading)
            .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
            .animation(.easeInOut(duration: 0.25), value: text)
    }

    private func transportControls(compact: Bool) -> some View {
        let side: CGFloat = compact ? 84 : 100
        return HStack(spacing: compact ? 36 : 24) {
            bigButton("backward.fill", side: side, label: "上一首") { player.previous() }
                .disabled(player.isFMMode)
            bigButton(player.isPlaying ? "pause.fill" : "play.fill", side: side * 1.3,
                      label: player.isPlaying ? "暂停" : "播放", prominent: true) {
                player.togglePlayPause()
            }
            bigButton("forward.fill", side: side, label: "下一首") { player.next() }
        }
        .frame(maxWidth: .infinity)
    }

    private var secondaryControls: some View {
        HStack(spacing: 20) {
            if let track = player.currentTrack {
                let liked = account.isLiked(track.id)
                pillButton(liked ? "heart.fill" : "heart", title: liked ? "已收藏" : "收藏",
                           tint: liked ? .pink : .white) {
                    Task { await account.toggleLike(trackID: track.id) }
                }
                let uploading = nas.uploadingTrackIDs.contains(track.id)
                pillButton(uploading ? "arrow.up.circle.fill" : "externaldrive.badge.plus",
                           title: uploading ? "上传中…" : "存到 NAS", tint: .white) {
                    Task { await NASUploader.shared.saveCurrentTrack() }
                }
                .disabled(uploading)
            }
        }
        .frame(maxWidth: .infinity)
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

    private func pillButton(_ symbol: String, title: String, tint: Color,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 26)
                .frame(height: 60)
                .background(.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
#endif

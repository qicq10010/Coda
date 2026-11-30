#if os(iOS)
import Foundation
import UIKit

/// Sends the song that is playing now to the self-hosted receiver in
/// `Extras/nas-receiver`, which writes it into the NAS music library with tags,
/// cover art and an .lrc file.
///
/// Wire format (POST {server}/api/upload, `Authorization: Bearer <token>`):
///   [4-byte big-endian length N][N bytes of UTF-8 JSON metadata][audio bytes]
/// A single stream keeps large lossless files off the heap on both ends.
@MainActor
final class NASUploader: ObservableObject {
    static let shared = NASUploader()

    @Published private(set) var uploadingTrackIDs: Set<Int> = []

    private init() {}

    enum UploadError: LocalizedError {
        case notConfigured, nothingPlaying, noAudio, server(Int, String), badURL

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "请先在设置 → NAS 里填写服务器地址"
            case .nothingPlaying: return "当前没有正在播放的歌曲"
            case .noAudio: return "这首歌还没加载好，播放几秒后再试"
            case .badURL: return "NAS 服务器地址格式不对"
            case .server(let code, let message):
                return message.isEmpty ? "NAS 返回错误 \(code)" : "NAS：\(message)"
            }
        }
    }

    private struct Metadata: Encodable {
        let title: String
        let artists: [String]
        let album: String
        let trackNo: Int
        let disc: String?
        let coverURL: String?
        let lyrics: String?
        let source: String
        let trackID: Int
        let ext: String
    }

    var isConfigured: Bool { !SettingsManager.shared.nasServerURL.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Entry point for the menu, the car screen and `coda://nas`.
    func saveCurrentTrack() async {
        let player = PlayerService.shared
        guard let track = player.currentTrack else {
            ToastCenter.shared.show(UploadError.nothingPlaying.localizedDescription); return
        }
        guard !uploadingTrackIDs.contains(track.id) else {
            ToastCenter.shared.show("《\(track.name)》正在上传"); return
        }
        do {
            let base = try serverURL()
            guard let audio = player.currentAudioSourceURL else { throw UploadError.noAudio }
            uploadingTrackIDs.insert(track.id)
            defer { uploadingTrackIDs.remove(track.id) }
            ToastCenter.shared.show("正在存到 NAS：\(track.name)")

            // Keep going for a while if the phone is locked mid-upload.
            let background = UIApplication.shared.beginBackgroundTask(withName: "coda.nas-upload")
            defer { UIApplication.shared.endBackgroundTask(background) }

            let lyrics = Self.lrc(from: player.lyrics)
            let token = SettingsManager.shared.nasToken
            let message = try await Task.detached(priority: .utility) {
                try await NASUploader.upload(track: track, audio: audio, lyrics: lyrics, base: base, token: token)
            }.value
            ToastCenter.shared.show(message.isEmpty ? "已存到 NAS：\(track.name)" : message)
        } catch {
            ToastCenter.shared.show("存到 NAS 失败：\(error.localizedDescription)")
        }
    }

    /// For the "test connection" row in settings.
    func ping() async -> String {
        do {
            let url = try serverURL().appendingPathComponent("api/ping")
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            Self.authorize(&request, token: SettingsManager.shared.nasToken)
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = reply?["message"] as? String ?? ""
            if code == 200 { return message.isEmpty ? "连接成功" : "连接成功 · \(message)" }
            if code == 401 { return "令牌不正确" }
            return "服务器返回 \(code)"
        } catch {
            return "连接失败：\(error.localizedDescription)"
        }
    }

    private func serverURL() throws -> URL {
        var text = SettingsManager.shared.nasServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw UploadError.notConfigured }
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), url.host != nil else { throw UploadError.badURL }
        return url
    }

    private nonisolated static func authorize(_ request: inout URLRequest, token: String) {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    }

    // MARK: - Upload (off the main actor)

    private nonisolated static func upload(track: Track, audio: URL, lyrics: String?,
                                           base: URL, token: String) async throws -> String {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("nas-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // 1. A local copy of the audio: the playing file, or the stream fetched again.
        let audioFile: URL
        if audio.isFileURL {
            audioFile = audio
        } else {
            let (downloaded, response) = try await URLSession.shared.download(from: audio)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(code) else { throw UploadError.server(code, "音频下载失败") }
            audioFile = work.appendingPathComponent("audio")
            try fm.moveItem(at: downloaded, to: audioFile)
        }

        // 2. Metadata + audio in one body file.
        let ext = sniffExtension(audioFile)
        let meta = Metadata(
            title: track.name,
            artists: track.artists.map(\.name).filter { !$0.isEmpty },
            album: track.album.name,
            trackNo: track.trackNo,
            disc: track.disc,
            coverURL: track.album.picUrl ?? track.platformSong?.coverURL?.absoluteString,
            lyrics: lyrics,
            source: track.platformSong?.source.rawValue ?? "netease",
            trackID: track.id,
            ext: ext)
        let metaData = try JSONEncoder().encode(meta)
        let body = work.appendingPathComponent("body")
        fm.createFile(atPath: body.path, contents: nil)
        let out = try FileHandle(forWritingTo: body)
        var length = UInt32(metaData.count).bigEndian
        try out.write(contentsOf: Data(bytes: &length, count: 4))
        try out.write(contentsOf: metaData)
        let input = try FileHandle(forReadingFrom: audioFile)
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try out.write(contentsOf: chunk)
        }
        try input.close()
        try out.close()

        // 3. POST.
        var request = URLRequest(url: base.appendingPathComponent("api/upload"))
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        authorize(&request, token: token)
        let (data, response) = try await URLSession.shared.upload(for: request, fromFile: body)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let text = reply?["message"] as? String ?? String(data: data, encoding: .utf8) ?? ""
        guard code == 200 else {
            if code == 401 { throw UploadError.server(code, "令牌不正确") }
            if code == 413 { throw UploadError.server(code, "文件太大，检查反向代理的上传大小限制") }
            throw UploadError.server(code, String(text.prefix(80)))
        }
        return text
    }

    /// Format from the file's first bytes; stream URLs rarely carry a usable extension.
    nonisolated static func sniffExtension(_ url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 12) else { return "mp3" }
        try? handle.close()
        let b = [UInt8](head)
        func ascii(_ range: Range<Int>) -> String {
            guard b.count >= range.upperBound else { return "" }
            return String(bytes: b[range], encoding: .ascii) ?? ""
        }
        if ascii(0..<4) == "fLaC" { return "flac" }
        if ascii(4..<8) == "ftyp" { return "m4a" }
        if ascii(0..<4) == "OggS" { return "ogg" }
        if ascii(0..<4) == "RIFF" { return "wav" }
        if ascii(0..<3) == "ID3" { return "mp3" }
        if b.count >= 2, b[0] == 0xFF, b[1] & 0xE0 == 0xE0 { return "mp3" }
        return url.pathExtension.isEmpty ? "mp3" : url.pathExtension.lowercased()
    }

    /// Back to plain LRC, translation lines kept as a second line at the same time.
    static func lrc(from lyrics: ParsedLyrics?) -> String? {
        guard let lyrics, !lyrics.isInstrumental, !lyrics.lines.isEmpty else { return nil }
        func stamp(_ t: TimeInterval) -> String {
            let total = max(0, t)
            let minutes = Int(total) / 60
            let seconds = total - Double(minutes * 60)
            return String(format: "[%02d:%05.2f]", minutes, seconds)
        }
        var out: [String] = []
        for line in lyrics.lines {
            out.append(stamp(line.time) + line.text)
            if let translation = line.translation, !translation.isEmpty {
                out.append(stamp(line.time) + translation)
            }
        }
        return out.joined(separator: "\n")
    }
}
#endif

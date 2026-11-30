#if os(iOS)
import SwiftUI

/// Settings for the extras: headphone auto-play, car mode and the NAS receiver.
struct ExtrasSettingsSections: View {
    @EnvironmentObject private var settings: SettingsManager
    @State private var pingResult: String?
    @State private var pinging = false

    var body: some View {
        Section {
            Toggle(isOn: $settings.autoPlayOnHeadphones) {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text("连接耳机或车机时自动播放")
                    Text("耳机、蓝牙音箱、车机蓝牙接入时继续播放上次的歌")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("连接耳机或车机时自动播放")
            Button {
                CarModeController.shared.open()
            } label: {
                Label("打开车载模式", systemImage: "car.fill")
            }
        } header: {
            Text("耳机与车载")
        } footer: {
            Text("iOS 不允许 App 被蓝牙连接直接唤醒。请在“快捷指令 → 自动化 → 蓝牙”里勾选你的车机和耳机，动作选“打开 URL”，填 coda://play（或 coda://car 直接进车载模式）。App 已在运行时，连上耳机会自动播放。")
        }

        Section {
            TextField("服务器地址，如 https://nas.example.com:9600", text: $settings.nasServerURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("令牌（与 NAS 上 TOKEN 一致）", text: $settings.nasToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button {
                pinging = true
                Task {
                    pingResult = await NASUploader.shared.ping()
                    pinging = false
                }
            } label: {
                HStack {
                    Text("测试连接")
                    Spacer()
                    if pinging {
                        ProgressView()
                    } else if let pingResult {
                        Text(pingResult)
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            .disabled(pinging || settings.nasServerURL.trimmingCharacters(in: .whitespaces).isEmpty)
            Toggle(isOn: $settings.nasPlayback) {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text("放不了时从 NAS 找")
                    Text("没版权或只有试听的歌，先在 NAS 曲库里找同一首来播")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $settings.autoSaveLikedToNAS) {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text("收藏时自动存到 NAS")
                    Text("给正在播放的歌点收藏，同时存一份到 NAS")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("NAS")
        } footer: {
            Text("播放页“更多”菜单里的“存到 NAS”会把当前歌曲连同封面、歌词存进 NAS 曲库。服务端见仓库 Extras/nas-receiver（需更新到第 2 版才能从 NAS 播放）。仅供个人收藏使用。")
        }

        Section {
            Toggle(isOn: $settings.liveActivityLyrics) {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text("灵动岛与锁屏歌词")
                    Text("播放时在灵动岛和锁屏显示当前歌词，长按灵动岛可展开")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $settings.keepSkippingFailures) {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text("一直跳过放不了的歌")
                    Text("默认连续 5 首放不了就停止；打开后会把整个列表试一遍")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            NavigationLink {
                PlaybackLogView()
            } label: {
                Label("播放日志", systemImage: "list.bullet.rectangle")
            }
        } header: {
            Text("播放")
        } footer: {
            Text("播放日志记录每次暂停、停止和跳过的原因，遇到“自己暂停了”时打开看看，也可以复制发给开发者。")
        }
    }
}
#endif

# Coda 扩展功能（自用补丁）

基于 Wow-CaiCai/Coda 0.1.4，只改 iOS/iPadOS，Mac 版不受影响。

## 新增功能

| 功能 | 位置 |
| --- | --- |
| 连接耳机 / 蓝牙 / 车机时自动播放 | 设置 → 耳机与车载 |
| 断点续播 | 原版已有：每 20 秒及暂停、退后台时保存进度，下次从同一位置接着放 |
| 存到 NAS（音频 + 封面 + 歌词 + 标签） | 播放页 “···” 菜单；车载模式按钮；`coda://nas` |
| 车载模式（大按钮、大字歌词、屏幕常亮） | 播放页 “···” 菜单；设置；`coda://car` |
| `coda://` 链接 | `play` `pause` `toggle` `next` `previous` `car` `nas` |

## 一、编译安装（Mac mini）

```sh
git clone https://github.com/Wow-CaiCai/Coda.git
cd Coda
git am /路径/coda-extras.patch      # 或 git apply coda-extras.patch
open ios/CodaIOS.xcodeproj
```

Xcode 里：选 CodaIOS 目标 → Signing & Capabilities → Team 选你自己的 Apple ID，
Bundle Identifier 改成自己的（如 `com.jabari.coda`）→ 连上 iPhone → ⌘R。

- 免费 Apple ID 签名 7 天过期，到期重新 ⌘R 一次即可（数据保留）。
- 如果手机上已经装着别处下载的 Coda，Bundle ID 不同会装成第二个 App；确认新版好用后删掉旧的。

## 二、快捷指令（只需一条）

iOS 不允许 App 被蓝牙连接直接唤醒，所以还需要一条自动化把 Coda 叫起来，播放由 App 自己决定：

1. 快捷指令 → 自动化 → 新建 → 蓝牙 → 设备里**勾选车机 WEY_2A06 和你的耳机** → 已连接 → 立即运行。
2. 动作只放一个：**打开 URL** → `coda://play`（进车载模式就填 `coda://car`）。
3. 删掉原来的 “打开 Coda / 等待 / 播放暂停”。

Coda 已经在后台运行时，连上耳机也会直接继续播放。

## 三、NAS 接收服务（绿联 NAS）

把 `Extras/nas-receiver` 整个文件夹传到 NAS，例如 `/volume3/docker/coda-nas/`，然后：

1. 编辑 `docker-compose.yml`：
   - `TOKEN` 改成一串随机字符；
   - `PUID` / `PGID` 改成你 NAS 账号的（SSH 里执行 `id` 查看），这样存进去的文件你能直接管理；
   - 音乐目录映射默认 `/volume3/机械/music:/music`，歌会存到 `music/Coda/歌手/专辑/`。
2. 在该目录执行 `docker compose up -d --build`（或用绿联 Docker 的 “项目” 导入这个 compose）。
3. 局域网测试：Coda 设置 → NAS → 地址填 `http://NAS局域网IP:9600`，令牌填 TOKEN → 测试连接。
4. 外网用：在 Lucky / 1Panel 加一条反代到 `127.0.0.1:9600`，例如 `https://coda.qicq.xyz`。
   **注意把反代的上传大小限制调大**（Nginx `client_max_body_size 1024m;`），否则无损歌曲会报 413。

存进去的歌会出现在 any-listen 等读同一目录的服务里。同一首歌重复上传会提示 “NAS 里已有”。

> 汽水音乐等平台的音频仅供个人收藏，不要外传。

## 改动的文件

- 新增 `Sources/Coda/Features/Extras/`：`HeadphoneAutoPlay.swift`、`NASUploader.swift`、`CarModeView.swift`、`ExtrasSettingsSections.swift`
- 新增 `Extras/nas-receiver/`：`server.py`、`Dockerfile`、`docker-compose.yml`
- 小改：`SettingsManager.swift`（3 个设置项）、`PlayerServiceIOS.swift`（暴露当前音频地址）、
  `IOSMainWindow.swift`（挂载车载模式、链接处理、启动自动播放）、`NowPlayingView.swift`（菜单项）、
  `SettingsView.swift`（设置分区）、`Info.plist`（注册 `coda://`、局域网权限说明）

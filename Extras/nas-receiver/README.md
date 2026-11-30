# Coda NAS 服务（nas-receiver）部署教程

部署在自己 NAS 上的小服务，配合 Coda（iPhone / iPad 修改版）使用：

- **存到 NAS**：播放页 “···” → “存到 NAS”，把正在播放的歌连同 **封面、歌词（.lrc）、标签** 存进 NAS 的音乐文件夹，按 `歌手/专辑/歌手 - 歌名.flac` 整理好。也可以设置成 “收藏时自动存”。
- **从 NAS 播放**：没版权、只有试听片段的歌，Coda 会先到 NAS 曲库里找同一首，找到就直接播 NAS 上的完整版。整个音乐文件夹都会被索引，原来就在 NAS 里的歌也能被找到。

存进来的就是普通音乐文件，Jellyfin、Navidrome、any-listen、Plex 等读同一个文件夹的服务都能直接用。

> 仅供个人收藏使用，请支持正版音乐。

---

## 准备

| 需要 | 说明 |
| --- | --- |
| 一台能跑 Docker 的设备 | 绿联、群晖、威联通、飞牛、Unraid、普通 Linux 都行 |
| 能 SSH 登录 | 绿联 / 群晖在系统设置里打开 SSH；或者用 NAS 自带的 Docker 图形界面导入 compose |
| 一个音乐文件夹 | 例如 `/volume1/music` |
| Coda 修改版 | 在 [仓库首页](../../README.md) 下载 |

---

## 第一步：把文件放到 NAS 上

在 NAS 上新建一个文件夹，例如 `/volume1/docker/coda-nas`，放入本目录的三个文件：

- `server.py`
- `Dockerfile`
- `docker-compose.yml`

**方法 A：命令行下载**（NAS 能访问 GitHub 时）

```sh
mkdir -p /volume1/docker/coda-nas && cd /volume1/docker/coda-nas
for f in server.py Dockerfile docker-compose.yml; do
  curl -LO https://raw.githubusercontent.com/qicq10010/Coda/main/Extras/nas-receiver/$f
done
```

**方法 B：手动上传**：在电脑上打开本目录，逐个点开文件 → 右上角 “Download raw file” 下载，再用 NAS 的文件管理上传到这个文件夹。

---

## 第二步：修改 docker-compose.yml

用 NAS 的文本编辑器打开 `docker-compose.yml`，改标着 **必改** 的四处：

**1. TOKEN（令牌）**：相当于密码，App 要填一样的。用下面的命令生成一串随机字符：

```sh
openssl rand -hex 16
```

**2. PUID / PGID**：让存进来的文件属于你自己的账号，方便在文件管理里删改。执行：

```sh
id
```

输出类似 `uid=1000(你的用户名) gid=10(admin) ...`，就填 `PUID: "1000"`、`PGID: "10"`。

**3. 音乐文件夹**：`volumes` 里冒号**左边**换成你 NAS 上真实的音乐目录，右边 `/music` 不要动：

```yaml
    volumes:
      - /volume1/music:/music
```

> 路径里有中文也没关系，例如 `/volume3/我的音乐:/music`。

---

## 第三步：启动

在这个文件夹里执行：

```sh
cd /volume1/docker/coda-nas
sudo docker compose up -d --build
```

看日志确认启动成功：

```sh
sudo docker logs -f coda-nas
```

看到这两行就成功了（按 `Ctrl + C` 退出日志，服务会继续在后台运行）：

```
Coda NAS receiver on port 9600, writing to /music/Coda
library indexed: 1234 songs in 56.7s
```

第一次扫描曲库要读每首歌的标签，歌多的话要几分钟；之后每 30 分钟自动更新，新存进来的歌会马上可用。

---

## 第四步：在 Coda 里连接

打开 Coda → **设置 → NAS**：

| 项目 | 填什么 |
| --- | --- |
| 服务器地址 | 见下面三种连接方式 |
| 令牌 | 第二步生成的 TOKEN |

点 **测试连接**，显示 `连接成功 · 曲库 xxx 首 · 剩余 xx GB` 就好了。

同一页还有两个开关：

- **放不了时从 NAS 找**（默认开）
- **收藏时自动存到 NAS**（默认关）

### 三种连接方式（选一种）

**方式 1：只在家里用（最简单）**

```
http://NAS的局域网IP:9600
```

局域网 IP 用 `ip -4 addr | grep inet` 查，一般是 `192.168.` 开头。第一次连接时 iPhone 会问 “允许查找本地网络设备”，选允许。

**方式 2：IPv6 直连（在外面也能用）**

如果 NAS 有公网 IPv6，并且有一个指向 NAS 的 DDNS 域名：

```
http://你的NAS域名:9600
```

还需要在路由器的 **IPv6 防火墙里放行 9600 端口**（TCP，入站，目标为 NAS）。手机所在网络也要有 IPv6，移动数据一般都有。

**方式 3：反向代理 + HTTPS（最稳）**

用 Nginx / Lucky / 1Panel / NPM 等反向代理到 `http://NAS地址:9600`，App 里填 `https://你的域名`。Nginx 示例：

```nginx
location / {
    proxy_pass http://NAS地址:9600;
    client_max_body_size 1024m;      # 必须：不加的话无损歌曲上传会报 413
    proxy_request_buffering off;
    proxy_read_timeout 600s;
}
```

如果 NAS 的 IPv6 地址经常变，把 `proxy_pass` 改成通过变量动态解析：

```nginx
    resolver 223.5.5.5 valid=60s;
    set $backend "http://你的NAS域名:9600";
    proxy_pass $backend;
```

---

## 更新

只需要替换 `server.py`，**不要覆盖 `docker-compose.yml`**（里面有你的令牌）：

```sh
cd /volume1/docker/coda-nas
sudo curl -L -o server.py https://raw.githubusercontent.com/qicq10010/Coda/main/Extras/nas-receiver/server.py
sudo docker compose up -d --build
```

---

## 常见问题

| 现象 | 原因与解决 |
| --- | --- |
| `permission denied ... docker.sock` | docker 命令前面加 `sudo` |
| 拉镜像卡住，或者 `i/o timeout`、`proxyconnect ... connection refused` | 国内连不上 Docker Hub。Dockerfile 已经用了国内镜像源 `docker.m.daocloud.io`，还不行就把第一行换成 `FROM docker.1ms.run/library/python:3.12-slim`；如果 Docker 配了代理，确认代理是开着的 |
| 测试连接显示 “令牌不正确” | App 里的令牌和 compose 里的 `TOKEN` 不一致，注意别多复制空格 |
| 测试连接失败 / 超时 | 先用局域网地址测试；外网连不上就检查防火墙端口、IPv6 和反向代理 |
| 上传报 413 | 反向代理没有设置 `client_max_body_size` |
| 存进去的文件删不掉 | `PUID` / `PGID` 没改对，改好后执行 `sudo docker compose up -d` |
| 曲库里的歌搜不到 | 等日志出现 `library indexed`；文件没有标签时会按 `歌手 - 歌名` 文件名识别 |
| 日志里有 `WARNING: TOKEN is empty` | 没设置令牌，任何人都能往你的曲库写文件，务必设置 |

---

## 安全提示

- **TOKEN 一定要用随机长字符串**，端口开放到公网时尤其重要。
- 服务只能读写映射进来的音乐文件夹，访问不到 NAS 上的其他文件。
- 令牌不会写进日志。

---

## 接口（给想自己折腾的人）

所有请求需要带 `Authorization: Bearer <TOKEN>`，或者在网址后面加 `?token=<TOKEN>`。

| 接口 | 说明 |
| --- | --- |
| `GET /api/ping` | `{"ok": true, "version": 2, "songs": 1234, "message": "..."}` |
| `POST /api/upload` | 请求体 = 4 字节大端长度 N + N 字节 JSON 元数据 + 音频数据 |
| `GET /api/search?title=&artist=` | `{"songs": [{title, artists, album, durationMS, size, ext, path}]}` |
| `GET /api/file?path=` | 音频文件，支持 Range 分段读取（可边下边播） |

环境变量：`TOKEN`、`MUSIC_DIR`（默认 `/music`）、`SUBDIR`（默认 `Coda`）、`PORT`（默认 `9600`）、`MAX_MB`（默认 `1024`）、`RESCAN_MIN`（默认 `30`）、`PUID`、`PGID`。

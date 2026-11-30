#!/usr/bin/env python3
"""Coda → NAS receiver.

Accepts songs sent by Coda's "存到 NAS" action and files them into the music
library as  <MUSIC_DIR>/<SUBDIR>/<Album artist>/<Album>/<Artist> - <Title>.<ext>
with tags, embedded cover art, cover.jpg and an .lrc sidecar.

Protocol
  GET  /api/ping     -> {"ok": true, "version": 1}
  POST /api/upload   body = [4-byte big-endian N][N bytes JSON metadata][audio bytes]
  Both require "Authorization: Bearer <TOKEN>" when TOKEN is set.

Environment
  TOKEN      shared secret (strongly recommended when exposed outside the LAN)
  MUSIC_DIR  library root inside the container          (default /music)
  SUBDIR     folder under MUSIC_DIR for Coda's songs     (default Coda; "" = root)
  PORT       listen port                                 (default 9600)
  MAX_MB     largest accepted upload                     (default 1024)
  PUID/PGID  owner given to new files and folders        (optional)
"""

import hmac
import json
import os
import re
import shutil
import struct
import sys
import tempfile
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import socket

TOKEN = os.environ.get("TOKEN", "")
MUSIC_DIR = os.environ.get("MUSIC_DIR", "/music")
SUBDIR = os.environ.get("SUBDIR", "Coda")
PORT = int(os.environ.get("PORT", "9600"))
MAX_BYTES = int(os.environ.get("MAX_MB", "1024")) * 1024 * 1024
PUID = os.environ.get("PUID")
PGID = os.environ.get("PGID")
ALLOWED_EXT = {"flac", "mp3", "m4a", "ogg", "wav"}
CHUNK = 1 << 20


def log(*args):
    print(*args, file=sys.stderr, flush=True)


def safe_name(text, fallback="未知"):
    text = re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", (text or "").strip())
    text = text.strip(" .")
    return (text[:80] or fallback)


def chown(path):
    if PUID is None or PGID is None:
        return
    try:
        os.chown(path, int(PUID), int(PGID))
    except OSError as error:
        log("chown failed", path, error)


def makedirs(path):
    """Create missing folders one by one so each gets the right owner."""
    missing = []
    current = path
    while not os.path.isdir(current):
        missing.append(current)
        current = os.path.dirname(current)
    for folder in reversed(missing):
        os.mkdir(folder)
        chown(folder)


def fetch_cover(url):
    if not url or not url.startswith(("http://", "https://")):
        return None
    try:
        request = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
        with urllib.request.urlopen(request, timeout=15) as response:
            data = response.read(10 * 1024 * 1024)
        return data if len(data) > 100 else None
    except Exception as error:  # a missing cover never fails the upload
        log("cover download failed:", error)
        return None


def cover_mime(data):
    return "image/png" if data[:8] == b"\x89PNG\r\n\x1a\n" else "image/jpeg"


def write_tags(path, ext, meta, cover):
    try:
        import mutagen  # noqa: F401
    except ImportError:
        log("mutagen not installed; skipping tags")
        return
    title = meta.get("title") or ""
    artists = [a for a in meta.get("artists") or [] if a]
    artist = " / ".join(artists)
    album_artist = artists[0] if artists else ""
    album = meta.get("album") or ""
    track_no = int(meta.get("trackNo") or 0)
    lyrics = meta.get("lyrics") or ""

    if ext == "flac":
        from mutagen.flac import FLAC, Picture
        audio = FLAC(path)
        audio["title"] = title
        audio["artist"] = artists or [""]
        audio["albumartist"] = album_artist
        audio["album"] = album
        if track_no:
            audio["tracknumber"] = str(track_no)
        if lyrics:
            audio["lyrics"] = lyrics
        if cover:
            picture = Picture()
            picture.type = 3
            picture.mime = cover_mime(cover)
            picture.data = cover
            audio.clear_pictures()
            audio.add_picture(picture)
        audio.save()
    elif ext == "mp3":
        from mutagen.id3 import ID3, ID3NoHeaderError, TIT2, TPE1, TPE2, TALB, TRCK, USLT, APIC
        try:
            tags = ID3(path)
        except ID3NoHeaderError:
            tags = ID3()
        tags.setall("TIT2", [TIT2(encoding=3, text=title)])
        tags.setall("TPE1", [TPE1(encoding=3, text=artist)])
        tags.setall("TPE2", [TPE2(encoding=3, text=album_artist)])
        tags.setall("TALB", [TALB(encoding=3, text=album)])
        if track_no:
            tags.setall("TRCK", [TRCK(encoding=3, text=str(track_no))])
        if lyrics:
            tags.setall("USLT", [USLT(encoding=3, lang="zho", desc="", text=lyrics)])
        if cover:
            tags.setall("APIC", [APIC(encoding=3, mime=cover_mime(cover), type=3, desc="Cover", data=cover)])
        tags.save(path, v2_version=3)
    elif ext == "m4a":
        from mutagen.mp4 import MP4, MP4Cover
        audio = MP4(path)
        audio["\xa9nam"] = [title]
        audio["\xa9ART"] = [artist]
        audio["aART"] = [album_artist]
        audio["\xa9alb"] = [album]
        if track_no:
            audio["trkn"] = [(track_no, 0)]
        if lyrics:
            audio["\xa9lyr"] = [lyrics]
        if cover:
            fmt = MP4Cover.FORMAT_PNG if cover_mime(cover) == "image/png" else MP4Cover.FORMAT_JPEG
            audio["covr"] = [MP4Cover(cover, imageformat=fmt)]
        audio.save()
    elif ext == "ogg":
        import mutagen
        audio = mutagen.File(path)
        if audio is not None:
            if audio.tags is None:
                audio.add_tags()
            audio["title"] = title
            audio["artist"] = artists or [""]
            audio["album"] = album
            audio["albumartist"] = album_artist
            if lyrics:
                audio["lyrics"] = lyrics
            audio.save()


def same_file(a, b):
    """Byte-compare two files (only called when the sizes already match)."""
    with open(a, "rb") as fa, open(b, "rb") as fb:
        while True:
            x, y = fa.read(CHUNK), fb.read(CHUNK)
            if x != y:
                return False
            if not x:
                return True


class Handler(BaseHTTPRequestHandler):
    server_version = "CodaNAS/1"

    def log_message(self, fmt, *args):
        log("%s - %s" % (self.address_string(), fmt % args))

    def reply(self, code, payload):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def authorized(self):
        if not TOKEN:
            return True
        header = self.headers.get("Authorization", "")
        return hmac.compare_digest(header.encode(), ("Bearer " + TOKEN).encode())

    def do_GET(self):
        if self.path.rstrip("/") != "/api/ping":
            return self.reply(404, {"message": "not found"})
        if not self.authorized():
            return self.reply(401, {"message": "令牌不正确"})
        free = shutil.disk_usage(MUSIC_DIR).free // (1024 ** 3)
        self.reply(200, {"ok": True, "version": 1, "message": f"剩余空间 {free} GB"})

    def do_POST(self):
        if self.path.rstrip("/") != "/api/upload":
            return self.reply(404, {"message": "not found"})
        if not self.authorized():
            return self.reply(401, {"message": "令牌不正确"})
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0
        if length <= 4:
            return self.reply(411, {"message": "缺少内容长度"})
        if length > MAX_BYTES:
            return self.reply(413, {"message": "文件太大"})

        remaining = length
        (meta_len,) = struct.unpack(">I", self.rfile.read(4))
        remaining -= 4
        if meta_len <= 0 or meta_len > 1024 * 1024 or meta_len >= remaining:
            return self.reply(400, {"message": "元数据格式错误"})
        try:
            meta = json.loads(self.rfile.read(meta_len).decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            return self.reply(400, {"message": "元数据不是有效 JSON"})
        remaining -= meta_len

        ext = str(meta.get("ext", "mp3")).lower()
        if ext not in ALLOWED_EXT:
            ext = "mp3"

        root = os.path.join(MUSIC_DIR, SUBDIR) if SUBDIR else MUSIC_DIR
        temp_dir = os.path.join(MUSIC_DIR, ".coda-tmp")
        os.makedirs(temp_dir, exist_ok=True)
        fd, temp_path = tempfile.mkstemp(dir=temp_dir, suffix="." + ext)
        try:
            with os.fdopen(fd, "wb") as out:
                while remaining > 0:
                    chunk = self.rfile.read(min(CHUNK, remaining))
                    if not chunk:
                        raise ConnectionError("upload ended early")
                    out.write(chunk)
                    remaining -= len(chunk)

            artists = [a for a in meta.get("artists") or [] if a]
            album_artist = safe_name(artists[0] if artists else "", "未知歌手")
            album = safe_name(meta.get("album"), "未知专辑")
            title = safe_name(meta.get("title"), "未知歌曲")
            artist_label = safe_name(", ".join(artists[:3]), "未知歌手")
            folder = os.path.join(root, album_artist, album)
            target = os.path.join(folder, f"{artist_label} - {title}.{ext}")

            cover = fetch_cover(meta.get("coverURL"))
            try:
                write_tags(temp_path, ext, meta, cover)
            except Exception as error:  # keep the song even if tagging fails
                log("tagging failed:", repr(error))

            makedirs(folder)
            if os.path.exists(target) and os.path.getsize(target) == os.path.getsize(temp_path) \
                    and same_file(target, temp_path):
                os.remove(temp_path)
                return self.reply(200, {"message": f"NAS 里已有：{title}", "path": target})
            shutil.move(temp_path, target)
            os.chmod(target, 0o644)
            chown(target)

            lyrics = meta.get("lyrics")
            if lyrics:
                lrc = os.path.splitext(target)[0] + ".lrc"
                with open(lrc, "w", encoding="utf-8") as handle:
                    handle.write(lyrics)
                chown(lrc)
            if cover:
                cover_path = os.path.join(folder, "cover.png" if cover_mime(cover) == "image/png" else "cover.jpg")
                if not os.path.exists(cover_path):
                    with open(cover_path, "wb") as handle:
                        handle.write(cover)
                    chown(cover_path)

            log("saved", target)
            self.reply(200, {"message": f"已存到 NAS：{title}", "path": target})
        except Exception as error:
            log("upload failed:", repr(error))
            try:
                self.reply(500, {"message": str(error)[:120]})
            except Exception:
                pass
        finally:
            if os.path.exists(temp_path):
                os.remove(temp_path)


class DualStackServer(ThreadingHTTPServer):
    address_family = socket.AF_INET6
    daemon_threads = True

    def server_bind(self):
        try:
            self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        except (AttributeError, OSError):
            pass
        super().server_bind()


def main():
    if not os.path.isdir(MUSIC_DIR):
        log(f"MUSIC_DIR {MUSIC_DIR} does not exist; mount your music folder there")
        sys.exit(1)
    if not TOKEN:
        log("WARNING: TOKEN is empty, anyone who can reach this port can write to your library")
    try:
        server = DualStackServer(("::", PORT), Handler)
    except OSError:
        server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    log(f"Coda NAS receiver on port {PORT}, writing to {os.path.join(MUSIC_DIR, SUBDIR)}")
    server.serve_forever()


if __name__ == "__main__":
    main()

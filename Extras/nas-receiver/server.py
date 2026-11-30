#!/usr/bin/env python3
"""Coda → NAS receiver.

Accepts songs sent by Coda's "存到 NAS" action and files them into the music
library as  <MUSIC_DIR>/<SUBDIR>/<Album artist>/<Album>/<Artist> - <Title>.<ext>
with tags, embedded cover art, cover.jpg and an .lrc sidecar.

Protocol
  GET  /api/ping                     -> {"ok": true, "version": 2, "songs": <indexed>}
  POST /api/upload                   body = [4-byte big-endian N][N bytes JSON metadata][audio bytes]
  GET  /api/search?title=&artist=    -> {"songs": [{title, artists, album, durationMS, size, ext, path}]}
  GET  /api/file?path=<relative>     the audio file, with Range support (for streaming)
  All require "Authorization: Bearer <TOKEN>" or "?token=<TOKEN>" when TOKEN is set.

The whole MUSIC_DIR is indexed (tags read with mutagen, cached in
MUSIC_DIR/.coda-index.json and refreshed every RESCAN_MIN minutes), so songs
that were already in the library can be found too, not only Coda's uploads.

Environment
  TOKEN      shared secret (strongly recommended when exposed outside the LAN)
  MUSIC_DIR  library root inside the container          (default /music)
  SUBDIR     folder under MUSIC_DIR for Coda's songs     (default Coda; "" = root)
  PORT       listen port                                 (default 9600)
  MAX_MB     largest accepted upload                     (default 1024)
  PUID/PGID  owner given to new files and folders        (optional)
  RESCAN_MIN minutes between library rescans              (default 30)
"""

import hmac
import json
import os
import re
import shutil
import struct
import sys
import tempfile
import threading
import time
import unicodedata
import urllib.parse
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
RESCAN_SECONDS = max(1, int(os.environ.get("RESCAN_MIN", "30"))) * 60
INDEX_FILE = os.path.join(MUSIC_DIR, ".coda-index.json")
MIME = {"flac": "audio/flac", "mp3": "audio/mpeg", "m4a": "audio/mp4", "ogg": "audio/ogg", "wav": "audio/wav"}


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


# ---------------------------------------------------------------- library index

def normalize(text):
    """Lowercase, full-width folded, without spaces or punctuation."""
    text = unicodedata.normalize("NFKC", text or "").lower()
    return "".join(ch for ch in text if ch.isalnum())


def base_title(text):
    """Title without bracketed versions: 晴天 (Live) -> 晴天."""
    return normalize(re.sub(r"[(（\[【].*?[)）\]】]", "", text or ""))


def read_tags(path):
    """(title, artists, album, seconds) from tags, falling back to 'Artist - Title' file names."""
    title, artists, album, seconds = "", [], "", 0.0
    try:
        import mutagen
        audio = mutagen.File(path, easy=True)
        if audio is not None:
            tags = audio.tags or {}
            title = (tags.get("title") or [""])[0]
            for value in tags.get("artist") or []:
                artists += [a.strip() for a in re.split(r"\s*(?:/|;|、|&|,)\s*", value) if a.strip()]
            album = (tags.get("album") or [""])[0]
            seconds = float(getattr(audio.info, "length", 0) or 0)
    except Exception as error:
        log("tag read failed:", path, repr(error))
    if not title:
        stem = os.path.splitext(os.path.basename(path))[0]
        if " - " in stem:
            left, title = stem.split(" - ", 1)
            artists = artists or [a.strip() for a in re.split(r"[,、&]", left) if a.strip()]
        else:
            title = stem
    return title, artists, album, seconds


class Library:
    def __init__(self):
        self.lock = threading.Lock()
        self.songs = {}  # relative path -> entry
        try:
            with open(INDEX_FILE, encoding="utf-8") as handle:
                self.songs = {song["path"]: song for song in json.load(handle)}
        except (OSError, ValueError, KeyError, TypeError):
            pass

    def count(self):
        with self.lock:
            return len(self.songs)

    def entry(self, full_path, previous=None):
        stat = os.stat(full_path)
        if previous and previous.get("mtime") == int(stat.st_mtime) and previous.get("size") == stat.st_size:
            return previous
        title, artists, album, seconds = read_tags(full_path)
        return {
            "path": os.path.relpath(full_path, MUSIC_DIR),
            "title": title, "artists": artists, "album": album,
            "durationMS": int(seconds * 1000), "size": stat.st_size, "mtime": int(stat.st_mtime),
            "ext": os.path.splitext(full_path)[1].lstrip(".").lower(),
        }

    def add(self, full_path):
        try:
            item = self.entry(full_path)
        except OSError:
            return
        with self.lock:
            self.songs[item["path"]] = item

    def scan(self):
        started = time.time()
        with self.lock:
            old = dict(self.songs)
        fresh = {}
        for folder, dirs, files in os.walk(MUSIC_DIR):
            dirs[:] = [d for d in dirs if not d.startswith(".") and d != "@eaDir"]
            for name in files:
                if name.startswith(".") or os.path.splitext(name)[1].lstrip(".").lower() not in ALLOWED_EXT:
                    continue
                full = os.path.join(folder, name)
                rel = os.path.relpath(full, MUSIC_DIR)
                try:
                    fresh[rel] = self.entry(full, old.get(rel))
                except OSError:
                    continue
        with self.lock:
            self.songs = fresh
        try:
            temp = INDEX_FILE + ".tmp"
            with open(temp, "w", encoding="utf-8") as handle:
                json.dump(list(fresh.values()), handle, ensure_ascii=False)
            os.replace(temp, INDEX_FILE)
            chown(INDEX_FILE)
        except OSError as error:
            log("index save failed:", error)
        log(f"library indexed: {len(fresh)} songs in {time.time() - started:.1f}s")

    def search(self, title, artist, limit=20):
        wanted, wanted_base = normalize(title), base_title(title)
        wanted_artist = normalize(artist)
        if not wanted:
            return []
        scored = []
        with self.lock:
            songs = list(self.songs.values())
        for song in songs:
            have, have_base = normalize(song["title"]), base_title(song["title"])
            if have == wanted:
                score = 3
            elif have_base and have_base == wanted_base:
                score = 2
            elif len(wanted_base) >= 2 and (wanted_base in have or have_base in wanted) and have_base:
                score = 1
            else:
                continue
            artists = normalize("".join(song["artists"]))
            if wanted_artist and artists and (wanted_artist in artists or artists in wanted_artist):
                score += 2
            scored.append((score, song))
        scored.sort(key=lambda pair: -pair[0])
        return [dict(song) for _, song in scored[:limit]]


LIBRARY = None


def rescan_forever():
    while True:
        try:
            LIBRARY.scan()
        except Exception as error:
            log("scan failed:", repr(error))
        time.sleep(RESCAN_SECONDS)


def library_path(relative):
    """Absolute path of a library file, or None when it escapes MUSIC_DIR."""
    root = os.path.realpath(MUSIC_DIR)
    full = os.path.realpath(os.path.join(root, relative or ""))
    if not full.startswith(root + os.sep) or not os.path.isfile(full):
        return None
    return full


class Handler(BaseHTTPRequestHandler):
    server_version = "CodaNAS/1"

    def log_message(self, fmt, *args):
        line = re.sub(r"token=[^&\s]*", "token=***", fmt % args)  # keep the token out of logs
        log("%s - %s" % (self.address_string(), line))

    def reply(self, code, payload):
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def authorized(self, query=None):
        if not TOKEN:
            return True
        header = self.headers.get("Authorization", "")
        if hmac.compare_digest(header.encode(), ("Bearer " + TOKEN).encode()):
            return True
        # Streaming players cannot set headers, so the file URL carries the token.
        token = (query or {}).get("token", [""])[0]
        return bool(token) and hmac.compare_digest(token.encode(), TOKEN.encode())

    def do_HEAD(self):
        self.do_GET(head_only=True)

    def do_GET(self, head_only=False):
        url = urllib.parse.urlsplit(self.path)
        route = url.path.rstrip("/")
        query = urllib.parse.parse_qs(url.query)
        if route not in ("/api/ping", "/api/search", "/api/file"):
            return self.reply(404, {"message": "not found"})
        if not self.authorized(query):
            return self.reply(401, {"message": "令牌不正确"})
        if route == "/api/ping":
            free = shutil.disk_usage(MUSIC_DIR).free // (1024 ** 3)
            songs = LIBRARY.count()
            return self.reply(200, {"ok": True, "version": 2, "songs": songs,
                                    "message": f"曲库 {songs} 首 · 剩余 {free} GB"})
        if route == "/api/search":
            title = query.get("title", [""])[0]
            artist = query.get("artist", [""])[0]
            return self.reply(200, {"songs": LIBRARY.search(title, artist)})
        return self.send_file(query.get("path", [""])[0], head_only)

    def send_file(self, relative, head_only):
        full = library_path(relative)
        if full is None:
            return self.reply(404, {"message": "文件不存在"})
        size = os.path.getsize(full)
        start, end = 0, size - 1
        ranged = False
        match = re.match(r"bytes=(\d*)-(\d*)$", self.headers.get("Range", "").strip())
        if match and (match.group(1) or match.group(2)):
            ranged = True
            if match.group(1):
                start = int(match.group(1))
                if match.group(2):
                    end = min(int(match.group(2)), size - 1)
            else:  # suffix range: the last N bytes
                start = max(0, size - int(match.group(2)))
            if start >= size or start > end:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.end_headers()
                return
        ext = os.path.splitext(full)[1].lstrip(".").lower()
        self.send_response(206 if ranged else 200)
        self.send_header("Content-Type", MIME.get(ext, "application/octet-stream"))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if ranged:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if head_only:
            return
        try:
            with open(full, "rb") as handle:
                handle.seek(start)
                remaining = end - start + 1
                while remaining > 0:
                    chunk = handle.read(min(CHUNK, remaining))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    remaining -= len(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass  # the player seeks by dropping connections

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

            LIBRARY.add(target)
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
    global LIBRARY
    LIBRARY = Library()
    threading.Thread(target=rescan_forever, daemon=True).start()
    try:
        server = DualStackServer(("::", PORT), Handler)
    except OSError:
        server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    log(f"Coda NAS receiver on port {PORT}, writing to {os.path.join(MUSIC_DIR, SUBDIR)}")
    server.serve_forever()


if __name__ == "__main__":
    main()

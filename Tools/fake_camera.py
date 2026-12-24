#!/usr/bin/env python3
"""A pretend Ricoh GR III web server for the GR Transfer app and its tests.

Standard library only. Two HTTP/1.1 servers run in one process: the camera
(with the real camera's one-request-at-a-time behaviour) and a control server
used by tests to inspect state and inject faults.

Camera answers Connection: close on every response.
"""

import argparse
import json
import os
import shutil
import signal
import socketserver
import struct
import subprocess
import sys
import tempfile
import threading
import time
from datetime import datetime, timedelta
from urllib.parse import parse_qs, unquote, urlsplit

PING_TIME = "2026-12-24T09:41:00"
TODAY = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0)
BASE_TIME = TODAY - timedelta(days=3)

# JPEG COM segment payloads are filled with a byte that is not 0xFF.
FILL_CHUNK = b"P" * 65536
MAX_SEG_PAYLOAD = 60000
CHUNK = 65536

CAMERA_MODEL = "RICOH GR III"


# The first photos were taken three days ago, then yesterday, then today. With `perDay` set, that
# many photos a day, the last ones today.
DAY_STARTS = ((15, 0, 8), (9, 1, 17), (0, 3, 11))
EXPOSURES = (("1.500", "5.6", "200", "0.0"), ("1.1000", "8.0", "200", "-0.3"), ("1.125", "4.0", "400", "-0.7"),
             ("1.250", "5.6", "200", "0.0"), ("1.60", "2.8", "1600", "0.3"))


def photo_datetime(index, per_day=0, total=0):
    today = TODAY
    if per_day:
        day = today - timedelta(days=(total - 1 - index) // per_day)
        return (day + timedelta(hours=8, seconds=index % per_day)).strftime("%Y-%m-%dT%H:%M:%S")
    first, ago, hour = next(d for d in DAY_STARTS if index >= d[0])
    taken = today - timedelta(days=ago) + timedelta(hours=hour, minutes=(index - first) * 7)
    if index >= 40:  # keeps big batches inside the day
        taken = today + timedelta(hours=18, seconds=index)
    return taken.strftime("%Y-%m-%dT%H:%M:%S")


def exposure(index):
    tv, av, sv, xv = EXPOSURES[index % len(EXPOSURES)]
    return {"av": av, "tv": tv, "sv": sv, "xv": xv}


def name_payload(folder, file):
    raw = ("GRFAKE:%s/%s" % (folder, file)).encode("ascii")
    assert 0xFF not in raw
    return raw


def pad_plan(src_len, first_payload_len, target):
    """Plan JPEG COM padding inserted after SOI.

    Returns (extra_bytes_in_first_payload, [later_payload_lengths], actual_size).
    If target is smaller than source plus the name segment, only the name
    segment is used and actual_size is that smaller file's length.
    """
    min_size = src_len + 4 + first_payload_len
    if target < min_size:
        return 0, [], min_size
    remaining = target - src_len - 4 - first_payload_len
    extra_first = 0
    segments = []
    while remaining > 0:
        if remaining < 5:
            extra_first = remaining
            remaining = 0
            break
        seg_total = min(remaining, MAX_SEG_PAYLOAD + 4)
        length_field = seg_total - 2
        # Neither byte of the COM length may be 0xFF.
        if (length_field & 0xFF) == 0xFF:
            seg_total -= 1
            length_field -= 1
        segments.append(seg_total - 4)
        remaining -= seg_total
    return extra_first, segments, target


def stream_padded_body(
    sock, src_path, src_len, p0, extra_first, seg_lens, limit=None, rate=0
):
    """Stream SOI + COM padding + the source JPEG tail.

    Never builds the whole padded file in memory. If limit is given, stops
    after that many body bytes. Returns the number of bytes sent.
    """
    sent = 0
    started = time.monotonic()

    def pace(count):
        # As slow as the camera's Wi-Fi, when asked for. Kept to the clock, because on a busy
        # Mac each short sleep takes longer than asked, and that adds up.
        if rate:
            early = (sent + count) / rate - (time.monotonic() - started)
            if early > 0:
                time.sleep(early)

    def send_bytes(data):
        nonlocal sent
        if not data:
            return limit is None or sent < limit
        if limit is not None:
            left = limit - sent
            if left <= 0:
                return False
            if len(data) > left:
                data = data[:left]
        sock.sendall(data)
        sent += len(data)
        return limit is None or sent < limit

    def send_fill(count):
        nonlocal sent
        while count > 0:
            if limit is not None and sent >= limit:
                return False
            n = min(count, len(FILL_CHUNK))
            if limit is not None:
                n = min(n, limit - sent)
            sock.sendall(FILL_CHUNK[:n])
            pace(n)
            sent += n
            count -= n
        return True

    if not send_bytes(b"\xff\xd8"):
        return sent
    first_len = len(p0) + extra_first
    if not send_bytes(b"\xff\xfe" + struct.pack(">H", first_len + 2)):
        return sent
    if not send_bytes(p0):
        return sent
    if extra_first and not send_fill(extra_first):
        return sent
    for plen in seg_lens:
        if limit is not None and sent >= limit:
            return sent
        if not send_bytes(b"\xff\xfe" + struct.pack(">H", plen + 2)):
            return sent
        if not send_fill(plen):
            return sent

    remaining = src_len - 2
    with open(src_path, "rb") as f:
        f.seek(2)
        while remaining > 0:
            if limit is not None and sent >= limit:
                return sent
            want = min(CHUNK, remaining)
            if limit is not None:
                want = min(want, limit - sent)
            if want <= 0:
                return sent
            data = f.read(want)
            if not data:
                return sent
            sock.sendall(data)
            sent += len(data)
            remaining -= len(data)
    return sent


def read_http_request(sock):
    buf = b""
    while b"\r\n\r\n" not in buf:
        try:
            chunk = sock.recv(4096)
        except OSError:
            return None
        if not chunk:
            return None
        buf += chunk
        if len(buf) > 65536:
            return None
    head, rest = buf.split(b"\r\n\r\n", 1)
    lines = head.split(b"\r\n")
    try:
        first = lines[0].decode("latin-1").split()
    except Exception:
        return None
    if len(first) < 2:
        return None
    method = first[0].upper()
    target = first[1]
    headers = {}
    for line in lines[1:]:
        if b":" in line:
            k, v = line.split(b":", 1)
            headers[k.strip().lower().decode("latin-1")] = (
                v.strip().decode("latin-1")
            )
    try:
        content_length = int(headers.get("content-length", "0") or "0")
    except ValueError:
        content_length = 0
    if content_length > 0:
        remaining = min(content_length, 1048576) - len(rest)
        while remaining > 0:
            try:
                chunk = sock.recv(min(65536, remaining))
            except OSError:
                break
            if not chunk:
                break
            remaining -= len(chunk)
    return method, target, headers


def send_json_response(sock, status, obj):
    body = json.dumps(obj, separators=(",", ":")).encode("utf-8")
    reason = "OK" if status == 200 else "Not Found"
    head = (
        "HTTP/1.1 %d %s\r\n"
        "Content-Type: application/json\r\n"
        "Content-Length: %d\r\n"
        "Connection: close\r\n\r\n" % (status, reason, len(body))
    ).encode("ascii")
    sock.sendall(head + body)
    return len(body)


def send_bytes_response(sock, data):
    head = (
        "HTTP/1.1 200 OK\r\n"
        "Content-Type: image/jpeg\r\n"
        "Content-Length: %d\r\n"
        "Connection: close\r\n\r\n" % len(data)
    ).encode("ascii")
    sock.sendall(head)
    sock.sendall(data)
    return len(data)


def make_thumbnails(pictures):
    """Make 160x120 padded thumbs once at startup with macOS sips.

    Returns (list of bytes-or-None, temp directory or None).
    """
    thumbs = [None] * len(pictures)
    sips = shutil.which("sips")
    if not sips or not pictures:
        return thumbs, None
    tmpdir = tempfile.mkdtemp(prefix="gr-fake-camera-")
    for i, src in enumerate(pictures):
        raw = os.path.join(tmpdir, "r%02d.jpg" % i)
        out = os.path.join(tmpdir, "t%02d.jpg" % i)
        try:
            r1 = subprocess.run(
                [sips, "--resampleWidth", "160", src, "--out", raw],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            if r1.returncode != 0 or not os.path.exists(raw):
                continue
            r2 = subprocess.run(
                [
                    sips,
                    "--padToHeightWidth",
                    "120",
                    "160",
                    "--padColor",
                    "000000",
                    raw,
                    "--out",
                    out,
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            if r2.returncode == 0 and os.path.exists(out):
                with open(out, "rb") as f:
                    data = f.read()
                if data:
                    thumbs[i] = data
        except OSError:
            pass
    return thumbs, tmpdir


class PhotoEntry(object):
    __slots__ = ("folder", "file", "index", "source_index", "source_path")

    def __init__(self, folder, file, index, source_index, source_path):
        self.folder = folder
        self.file = file
        self.index = index
        self.source_index = source_index
        self.source_path = source_path

    @property
    def key(self):
        return self.folder + "/" + self.file


def _bool_value(value):
    return value.strip().lower() in ("1", "true", "yes", "on")


def _count_value(value):
    low = value.strip().lower()
    if low in ("", "false", "no", "off"):
        return 0
    if low in ("true", "yes", "on"):
        return 1
    return max(0, int(low))


class App(object):
    def __init__(self, args, pictures, source_sizes, thumbs):
        self.args = args
        self.pictures = pictures
        self.source_sizes = source_sizes
        self.thumbs = thumbs
        self.state_lock = threading.RLock()
        self.camera_lock = threading.Lock()

        self.online = True
        self.new = max(0, args.new)
        self.per_day = 0
        self.rate = 0
        self.delay = max(0.0, args.delay)
        self.downloads = {}
        self.downloads_by_size = {"xs": 0, "full": 0}
        self.finished = False
        self.drop_after = None
        self.truncate_next = 0
        self.error_next = 0

        self._cache_new = None
        self._cache_photos = []
        self._cache_index = {}

    # ---- state ---------------------------------------------------------

    def snapshot(self):
        with self.state_lock:
            return {
                "online": self.online,
                "new": self.new,
                "downloads": dict(self.downloads),
                "downloadsBySize": dict(self.downloads_by_size),
                "finished": self.finished,
            }

    def is_online(self):
        with self.state_lock:
            return self.online

    def get_photos(self, new):
        with self.state_lock:
            if self._cache_new != new:
                entries = []
                index = {}
                if self.pictures and new > 0:
                    # A fixed split keeps ids the same when --new changes.
                    half = self.args.folder_split or (new + 1) // 2
                    count = len(self.pictures)
                    for i in range(new):
                        folder = "100RICOH" if i < half else "101RICOH"
                        file = "R%07d.JPG" % (1001 + i)
                        src_idx = i % count
                        entry = PhotoEntry(
                            folder, file, i, src_idx, self.pictures[src_idx]
                        )
                        entries.append(entry)
                        index[folder + "/" + file] = entry
                self._cache_photos = entries
                self._cache_index = index
                self._cache_new = new
            return self._cache_photos, self._cache_index

    def full_size(self, entry):
        src_len = self.source_sizes[entry.source_index]
        p0 = name_payload(entry.folder, entry.file)
        _, _, actual = pad_plan(src_len, len(p0), self.args.size_full)
        return actual

    def taken(self, entry):
        with self.state_lock:
            return photo_datetime(entry.index, self.per_day, self.new)

    def photo_file_obj(self, entry):
        return {
            "name": entry.file,
            "size": self.full_size(entry),
            "datetime": self.taken(entry),
            "orientation": 1,
            "aspectRatio": "3:2",
            **exposure(entry.index),
            "gpsInfo": "",
        }

    def extra_file_obj(self, name, size, datetime_text, orientation):
        obj = {
            "name": name,
            "size": size,
            "datetime": datetime_text,
            "orientation": orientation,
            "aspectRatio": "3:2",
            "av": "2.8",
            "tv": "1.250",
            "sv": "200",
            "xv": "0.0",
            "gpsInfo": "",
        }
        return obj

    # ---- control server ------------------------------------------------

    def control_request(self, method, target):
        split = urlsplit(target)
        path = split.path
        if method != "GET":
            return 404, {"errCode": 404, "errMsg": "Not Found"}

        if path == "/state":
            return 200, self.snapshot()

        if path == "/reset":
            with self.state_lock:
                self.online = True
                self.new = max(0, self.args.new)
                self.per_day = 0
                self.rate = 0
                self.delay = max(0.0, self.args.delay)
                self.downloads = {}
                self.downloads_by_size = {"xs": 0, "full": 0}
                self.finished = False
                self.drop_after = None
                self.truncate_next = 0
                self.error_next = 0
                self._cache_new = None
            return 200, self.snapshot()

        if path == "/set":
            q = parse_qs(split.query, keep_blank_values=True)
            with self.state_lock:
                if "online" in q:
                    self.online = _bool_value(q["online"][-1])
                if "delay" in q:
                    try:
                        self.delay = max(0.0, float(q["delay"][-1]))
                    except ValueError:
                        pass
                if "new" in q:
                    try:
                        self.new = max(0, int(q["new"][-1]))
                        self._cache_new = None
                    except ValueError:
                        pass
                if "rate" in q:
                    try:
                        self.rate = max(0, int(q["rate"][-1]))
                    except ValueError:
                        pass
                if "perDay" in q:
                    try:
                        self.per_day = max(0, int(q["perDay"][-1]))
                    except ValueError:
                        pass
                if "dropAfter" in q:
                    raw = q["dropAfter"][-1].strip()
                    if raw == "" or raw.lower() in ("none", "null") or raw.startswith("-"):
                        self.drop_after = None
                    else:
                        try:
                            self.drop_after = max(0, int(raw))
                        except ValueError:
                            pass
                if "truncateNext" in q:
                    try:
                        self.truncate_next = _count_value(q["truncateNext"][-1])
                    except ValueError:
                        pass
                if "errorNext" in q:
                    try:
                        self.error_next = _count_value(q["errorNext"][-1])
                    except ValueError:
                        pass
            return 200, self.snapshot()

        return 404, {"errCode": 404, "errMsg": "Not Found"}

    # ---- camera server -------------------------------------------------

    def camera_handle(self, sock):
        # Wait for the single camera slot, but close at once while offline.
        while True:
            if not self.is_online():
                return
            if self.camera_lock.acquire(timeout=0.05):
                break
        try:
            if not self.is_online():
                return
            sock.settimeout(60)
            self._handle_camera_locked(sock)
        finally:
            self.camera_lock.release()

    def _handle_camera_locked(self, sock):
        req = read_http_request(sock)
        if req is None:
            return
        method, target, _headers = req
        split = urlsplit(target)
        path = split.path
        query = parse_qs(split.query, keep_blank_values=True)

        status, sent = 404, 0
        try:
            status, sent = self._dispatch_camera(sock, method, path, query)
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError, TimeoutError, OSError):
            pass
        finally:
            print(
                "%s %s %d %d" % (method, target, status, sent),
                flush=True,
            )

    def _dispatch_camera(self, sock, method, path, query):
        if method == "GET" and path == "/v1/ping":
            return self._send_json(
                sock,
                200,
                {"errCode": 200, "errMsg": "OK", "datetime": PING_TIME},
            )

        if method == "GET" and path == "/v1/props":
            with self.state_lock:
                new = self.new
            return self._send_json(
                sock,
                200,
                {
                    "errCode": 200,
                    "errMsg": "OK",
                    "manufacturer": "RICOH IMAGING COMPANY, LTD.",
                    "model": CAMERA_MODEL,
                    "serialNo": "FAKE0000",
                    "firmwareVersion": "2.20",
                    "macAddress": "00:00:00:00:00:00",
                    "battery": 72,
                    "ssid": "GR_FAKE00",
                    "key": "fakepass",
                    "storages": [
                        {"name": "in", "equipped": True, "available": False},
                        {
                            "name": "sd1",
                            "equipped": True,
                            "available": True,
                            "writable": True,
                            "format": "jpeg",
                            "numOfPhotos": new,
                            "remain": 1204,
                        },
                    ],
                },
            )

        if method == "GET" and path == "/v1/photos":
            after = query.get("after", [None])[-1] or None
            return self._send_json(
                sock,
                200,
                {"errCode": 200, "errMsg": "OK", "dirs": self.build_listing(after)},
            )

        if method == "POST" and path == "/v1/device/finish":
            with self.state_lock:
                self.online = False
                self.finished = True
            return self._send_json(sock, 200, {"errCode": 200, "errMsg": "OK"})

        if method == "GET" and path.startswith("/v1/photos/"):
            parts = path.split("/")
            if len(parts) == 6 and parts[5] == "info":
                folder = unquote(parts[3])
                file = unquote(parts[4])
                entry = self._lookup(folder, file)
                if entry is not None:
                    return self._serve_info(sock, entry)
            elif len(parts) == 5:
                folder = unquote(parts[3])
                file = unquote(parts[4])
                entry = self._lookup(folder, file)
                if entry is not None:
                    return self._serve_image(sock, entry, query)

        return self._send_json(sock, 404, {"errCode": 404, "errMsg": "Not Found"})

    def _lookup(self, folder, file):
        with self.state_lock:
            new = self.new
        _entries, index = self.get_photos(new)
        return index.get(folder + "/" + file)

    def build_listing(self, after):
        with self.state_lock:
            new = self.new
        entries, _index = self.get_photos(new)
        if new <= 0 or not entries:
            return []

        files_by_folder = {"100RICOH": [], "101RICOH": []}
        files_by_folder["100RICOH"].append(
            self.extra_file_obj(
                "R0001001.DNG", 20000000, BASE_TIME.strftime("%Y-%m-%dT%H:%M:%S"), 1
            )
        )
        for entry in entries:
            files_by_folder[entry.folder].append(self.photo_file_obj(entry))
        files_by_folder["101RICOH"].append(
            self.extra_file_obj(
                "R0009000.MOV", 12345678, BASE_TIME.strftime("%Y-%m-%dT%H:%M:%S"), 1
            )
        )

        flat = []
        for folder in ("100RICOH", "101RICOH"):
            for obj in sorted(files_by_folder[folder], key=lambda o: o["name"]):
                flat.append((folder, obj))

        if after:
            pos = None
            for i, (folder, obj) in enumerate(flat):
                if folder + "/" + obj["name"] == after:
                    pos = i
                    break
            if pos is None:
                flat = []
            else:
                flat = flat[pos + 1:]

        flat = flat[:3000]
        dirs = []
        for folder in ("100RICOH", "101RICOH"):
            files = [obj["name"] for f, obj in flat if f == folder]
            if files:
                dirs.append({"name": folder, "files": files})
        return dirs

    def _send_json(self, sock, status, obj):
        return status, send_json_response(sock, status, obj)

    def _serve_info(self, sock, entry):
        src_len = self.source_sizes[entry.source_index]
        p0 = name_payload(entry.folder, entry.file)
        _, _, actual_full = pad_plan(src_len, len(p0), self.args.size_full)
        obj = {
            "errCode": 200,
            "errMsg": "OK",
            "cameraModel": CAMERA_MODEL,
            "dir": entry.folder,
            "file": entry.file,
            "size": actual_full,
            "datetime": self.taken(entry),
            "orientation": 1,
            "aspectRatio": "3:2",
            **exposure(entry.index),
            "gpsInfo": "",
        }
        return self._send_json(sock, 200, obj)

    def _serve_image(self, sock, entry, query):
        size_param = query.get("size", [""])[-1] or "full"
        if size_param == "thumb":
            data = self.thumbs[entry.source_index]
            if data is None:
                with open(entry.source_path, "rb") as f:
                    data = f.read()
            return 200, send_bytes_response(sock, data)
        if size_param == "view":
            with open(entry.source_path, "rb") as f:
                data = f.read()
            return 200, send_bytes_response(sock, data)
        if size_param not in ("xs", "full"):
            size_param = "full"

        target = (
            self.args.size_xs if size_param == "xs" else self.args.size_full
        )
        src_len = self.source_sizes[entry.source_index]
        p0 = name_payload(entry.folder, entry.file)

        with self.state_lock:
            if self.error_next > 0:
                self.error_next -= 1
                plan = "error"
            elif self.drop_after is not None and self.drop_after <= 0:
                self.drop_after = None
                self.online = False
                plan = "drop"
            elif self.truncate_next > 0:
                self.truncate_next -= 1
                plan = "truncate"
            else:
                plan = "full"
            delay = self.delay
            rate = self.rate

        if plan == "error":
            body = b'{"errCode":500,"errMsg":"Internal Server Error"}'
            head = (
                "HTTP/1.1 200 OK\r\n"
                "Content-Type: image/jpeg\r\n"
                "Content-Length: %d\r\n"
                "Connection: close\r\n\r\n" % len(body)
            ).encode("ascii")
            sock.sendall(head)
            if delay > 0:
                time.sleep(delay)
            sock.sendall(body)
            return 200, len(body)

        extra_first, seg_lens, actual = pad_plan(src_len, len(p0), target)
        head = (
            "HTTP/1.1 200 OK\r\n"
            "Content-Type: image/jpeg\r\n"
            "Content-Length: %d\r\n"
            "Connection: close\r\n\r\n" % actual
        ).encode("ascii")
        sock.sendall(head)
        if delay > 0:
            time.sleep(delay)

        if plan == "full":
            limit = actual
        else:
            limit = max(1, actual // 2)
        sent = stream_padded_body(
            sock,
            entry.source_path,
            src_len,
            p0,
            extra_first,
            seg_lens,
            limit,
            rate,
        )

        if plan == "full" and sent == actual:
            with self.state_lock:
                self.downloads[entry.key] = self.downloads.get(entry.key, 0) + 1
                self.downloads_by_size[size_param] += 1
                if self.drop_after is not None and self.drop_after > 0:
                    self.drop_after -= 1
        return 200, sent


class _ThreadedServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True
    request_queue_size = 64

    def handle_error(self, request, client_address):
        # Broken pipes and resets are expected when a test drops a connection.
        pass


class CameraServer(_ThreadedServer):
    def __init__(self, addr, app):
        self.app = app
        super().__init__(addr, CameraHandler)


class ControlServer(_ThreadedServer):
    def __init__(self, addr, app):
        self.app = app
        super().__init__(addr, ControlHandler)


class CameraHandler(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            self.server.app.camera_handle(self.request)
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError, TimeoutError, OSError):
            pass


class ControlHandler(socketserver.BaseRequestHandler):
    def handle(self):
        sock = self.request
        try:
            sock.settimeout(30)
            req = read_http_request(sock)
            if req is None:
                return
            method, target, _headers = req
            status, obj = self.server.app.control_request(method, target)
            send_json_response(sock, status, obj)
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError, TimeoutError, OSError):
            pass


def parse_args(argv=None):
    p = argparse.ArgumentParser(
        description="Pretend Ricoh GR III web server plus a test control server."
    )
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=8080)
    p.add_argument("--control-port", type=int, default=8099)
    p.add_argument("--new", type=int, default=23)
    p.add_argument("--folder-split", type=int, help="photos in the first folder (default: half)")
    p.add_argument("--size-xs", type=int, default=300000)
    p.add_argument("--size-full", type=int, default=2000000)
    p.add_argument("--delay", type=float, default=0.0)
    return p.parse_args(argv)


def main(argv=None):
    args = parse_args(argv)
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    img_dir = os.path.join(root, "mocks", "img")
    pictures = []
    if os.path.isdir(img_dir):
        for name in os.listdir(img_dir):
            if name.lower().endswith(".jpg"):
                path = os.path.join(img_dir, name)
                if os.path.isfile(path):
                    pictures.append(path)
    pictures.sort()
    # Same pictures in the same places as the mock (newest first there, oldest first here).
    try:
        with open(os.path.join(root, "mocks", "build.mjs"), encoding="utf-8") as f:
            order = f.read().split("const ids='", 1)[1].split("'", 1)[0].split()[::-1]
        pictures.sort(key=lambda p: order.index(os.path.splitext(os.path.basename(p))[0]))
    except (OSError, IndexError, ValueError):
        pass
    source_sizes = [os.path.getsize(p) for p in pictures]
    thumbs, tmpdir = make_thumbnails(pictures)
    app = App(args, pictures, source_sizes, thumbs)

    stop_event = threading.Event()

    def on_signal(signum, frame):
        stop_event.set()

    old_term = signal.signal(signal.SIGTERM, on_signal)
    old_int = signal.signal(signal.SIGINT, on_signal)

    cam_server = None
    ctl_server = None
    cam_thread = None
    ctl_thread = None
    cam_started = False
    ctl_started = False
    try:
        cam_server = CameraServer((args.host, args.port), app)
        ctl_server = ControlServer(("127.0.0.1", args.control_port), app)
        cam_port = cam_server.server_address[1]
        ctl_port = ctl_server.server_address[1]
        cam_thread = threading.Thread(
            target=cam_server.serve_forever,
            kwargs={"poll_interval": 0.1},
            daemon=True,
        )
        ctl_thread = threading.Thread(
            target=ctl_server.serve_forever,
            kwargs={"poll_interval": 0.1},
            daemon=True,
        )
        cam_thread.start()
        cam_started = True
        ctl_thread.start()
        ctl_started = True
        print("camera http://%s:%d/v1" % (args.host, cam_port), flush=True)
        print("control http://127.0.0.1:%d" % ctl_port, flush=True)
        while not stop_event.wait(0.5):
            pass
    except KeyboardInterrupt:
        pass
    finally:
        if cam_server is not None:
            if cam_started:
                cam_server.shutdown()
            cam_server.server_close()
        if ctl_server is not None:
            if ctl_started:
                ctl_server.shutdown()
            ctl_server.server_close()
        if cam_thread is not None:
            cam_thread.join(timeout=1.0)
        if ctl_thread is not None:
            ctl_thread.join(timeout=1.0)
        signal.signal(signal.SIGTERM, old_term)
        signal.signal(signal.SIGINT, old_int)
        if tmpdir:
            shutil.rmtree(tmpdir, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())

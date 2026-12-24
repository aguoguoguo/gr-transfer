#!/usr/bin/env python3
"""Tests for Tools/fake_camera.py. Run: python3 -m unittest Tools/test_fake_camera.py"""

import http.client
import json
import os
import queue
import re
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SCRIPT = os.path.join(HERE, "fake_camera.py")
IMG_DIR = os.path.join(ROOT, "mocks", "img")


class FakeCamera(object):
    def __init__(self, overrides=None):
        opts = {
            "--host": "127.0.0.1",
            "--port": "0",
            "--control-port": "0",
            "--new": "6",
            "--size-xs": "40000",
            "--size-full": "60000",
            "--delay": "0",
        }
        if overrides:
            opts.update(overrides)
        cmd = [sys.executable, SCRIPT]
        for key, value in opts.items():
            cmd.extend([key, str(value)])

        self.proc = subprocess.Popen(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        self.lines = []
        self.q = queue.Queue()
        self.reader = threading.Thread(target=self._read_stdout, daemon=True)
        self.reader.start()
        self.camera_port = None
        self.control_port = None

        deadline = time.time() + 20
        while (self.camera_port is None or self.control_port is None) and time.time() < deadline:
            try:
                line = self.q.get(timeout=0.2)
            except queue.Empty:
                if self.proc.poll() is not None:
                    err = self.proc.stderr.read()
                    raise RuntimeError("fake_camera exited early: %s" % err)
                continue
            self.lines.append(line)
            m = re.match(r"^camera http://.*:(\d+)/v1$", line)
            if m:
                self.camera_port = int(m.group(1))
            m = re.match(r"^control http://127\.0\.0\.1:(\d+)$", line)
            if m:
                self.control_port = int(m.group(1))
        if self.camera_port is None or self.control_port is None:
            self.stop()
            raise RuntimeError("fake_camera did not print its ports")

    def _read_stdout(self):
        for line in self.proc.stdout:
            self.q.put(line.rstrip("\n"))

    def stop(self):
        if self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=5)
        for stream in (self.proc.stdout, self.proc.stderr):
            try:
                stream.close()
            except Exception:
                pass


def http_request(port, method, path, timeout=5):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=timeout)
    try:
        conn.request(method, path)
        resp = conn.getresponse()
        body = resp.read()
        headers = dict((k.lower(), v) for k, v in resp.getheaders())
        return resp.status, headers, body
    finally:
        conn.close()


def camera_get(port, path):
    return http_request(port, "GET", path)


def control_get(port, path):
    status, headers, body = http_request(port, "GET", path)
    return status, json.loads(body.decode("utf-8"))


def raw_get(port, path, timeout=5):
    s = socket.create_connection(("127.0.0.1", port), timeout=timeout)
    try:
        req = (
            "GET %s HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n" % path
        ).encode("ascii")
        s.sendall(req)
        chunks = []
        while True:
            try:
                chunk = s.recv(65536)
            except (ConnectionResetError, socket.timeout):
                break
            if not chunk:
                break
            chunks.append(chunk)
        return b"".join(chunks)
    finally:
        s.close()


def split_raw_http(data):
    head, _sep, body = data.partition(b"\r\n\r\n")
    lines = head.split(b"\r\n")
    status = int(lines[0].split()[1])
    headers = {}
    for line in lines[1:]:
        if b":" in line:
            k, v = line.split(b":", 1)
            headers[k.strip().lower().decode("latin-1")] = v.strip().decode("latin-1")
    return status, headers, body


def sorted_pictures():
    """In the order the fake camera uses them: the mock's order, backwards."""
    with open(os.path.join(IMG_DIR, "..", "build.mjs"), encoding="utf-8") as f:
        ids = f.read().split("const ids='", 1)[1].split("'", 1)[0].split()
    return [os.path.join(IMG_DIR, name + ".jpg") for name in reversed(ids)]


class FakeCameraTests(unittest.TestCase):
    def setUp(self):
        self.srv = FakeCamera()
        self.addCleanup(self.srv.stop)
        self.cam = self.srv.camera_port
        self.ctl = self.srv.control_port

    def test_ping_props_and_unknown_route(self):
        status, headers, body = camera_get(self.cam, "/v1/props")
        self.assertEqual(status, 200)
        self.assertEqual(headers["content-type"], "application/json")
        self.assertEqual(headers["connection"], "close")
        props = json.loads(body)
        self.assertEqual(props["errCode"], 200)
        self.assertEqual(props["errMsg"], "OK")
        self.assertEqual(props["model"], "RICOH GR III")
        self.assertEqual(props["manufacturer"], "RICOH IMAGING COMPANY, LTD.")
        self.assertEqual(props["serialNo"], "FAKE0000")
        self.assertEqual(props["firmwareVersion"], "2.20")
        self.assertEqual(props["macAddress"], "00:00:00:00:00:00")
        self.assertEqual(props["battery"], 72)
        self.assertEqual(props["ssid"], "GR_FAKE00")
        self.assertEqual(props["key"], "fakepass")
        sd1 = props["storages"][1]
        self.assertEqual(sd1["name"], "sd1")
        self.assertEqual(sd1["numOfPhotos"], 6)

        status, headers, body = camera_get(self.cam, "/v1/ping")
        self.assertEqual(status, 200)
        self.assertEqual(
            json.loads(body),
            {"errCode": 200, "errMsg": "OK", "datetime": "2026-12-24T09:41:00"},
        )

        status, headers, body = camera_get(self.cam, "/v1/nope")
        self.assertEqual(status, 404)
        self.assertEqual(json.loads(body), {"errCode": 404, "errMsg": "Not Found"})

    def test_listing_has_jpg_dng_mov_and_paging(self):
        status, headers, body = camera_get(self.cam, "/v1/photos")
        self.assertEqual(status, 200)
        listing = json.loads(body)
        self.assertEqual(listing["errCode"], 200)
        dirs = listing["dirs"]
        self.assertEqual([d["name"] for d in dirs], ["100RICOH", "101RICOH"])

        names_by_dir = dict(
            (d["name"], list(d["files"])) for d in dirs
        )
        names = names_by_dir["100RICOH"] + names_by_dir["101RICOH"]
        jpgs = [n for n in names if n.endswith(".JPG")]
        dngs = [n for n in names if n.endswith(".DNG")]
        movs = [n for n in names if n.endswith(".MOV")]
        self.assertEqual(len(jpgs), 6)
        self.assertEqual(jpgs[0], "R0001001.JPG")
        self.assertEqual(jpgs[-1], "R0001006.JPG")
        self.assertEqual(dngs, ["R0001001.DNG"])
        self.assertEqual(movs, ["R0009000.MOV"])
        self.assertIn("R0001001.DNG", names_by_dir["100RICOH"])
        self.assertIn("R0009000.MOV", names_by_dir["101RICOH"])

        # Paging after the DNG keeps the JPEGs and everything after it.
        status, headers, body = camera_get(
            self.cam, "/v1/photos?after=100RICOH/R0001001.DNG"
        )
        self.assertEqual(status, 200)
        dirs = json.loads(body)["dirs"]
        names_by_dir = dict(
            (d["name"], list(d["files"])) for d in dirs
        )
        self.assertEqual(
            names_by_dir["100RICOH"],
            ["R0001001.JPG", "R0001002.JPG", "R0001003.JPG"],
        )
        self.assertEqual(len(names_by_dir["101RICOH"]), 4)

        # After the last 100RICOH JPEG, only 101RICOH remains.
        status, headers, body = camera_get(
            self.cam, "/v1/photos?after=100RICOH/R0001003.JPG"
        )
        self.assertEqual(status, 200)
        dirs = json.loads(body)["dirs"]
        self.assertEqual([d["name"] for d in dirs], ["101RICOH"])
        self.assertEqual(len(dirs[0]["files"]), 4)

        # After the very last file there is nothing left.
        status, headers, body = camera_get(
            self.cam, "/v1/photos?after=101RICOH/R0009000.MOV"
        )
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body)["dirs"], [])

    def test_info_matches_full_body_and_view_thumb(self):
        path = "/v1/photos/100RICOH/R0001001.JPG"
        status, headers, body = camera_get(self.cam, path + "/info")
        self.assertEqual(status, 200)
        self.assertEqual(headers["content-type"], "application/json")
        info = json.loads(body)
        self.assertEqual(info["errCode"], 200)
        self.assertEqual(info["cameraModel"], "RICOH GR III")
        self.assertEqual(info["dir"], "100RICOH")
        self.assertEqual(info["file"], "R0001001.JPG")
        self.assertRegex(info["datetime"], r"^\d{4}-\d\d-\d\dT11:00:00$")
        self.assertEqual(info["orientation"], 1)
        self.assertEqual(info["aspectRatio"], "3:2")
        self.assertEqual(info["av"], "5.6")
        self.assertEqual(info["tv"], "1.500")
        self.assertEqual(info["sv"], "200")
        self.assertEqual(info["xv"], "0.0")
        self.assertEqual(info["gpsInfo"], "")

        status, headers, body = camera_get(self.cam, path + "?size=full")
        self.assertEqual(status, 200)
        self.assertEqual(headers["content-type"], "image/jpeg")
        self.assertEqual(int(headers["content-length"]), info["size"])
        self.assertEqual(len(body), info["size"])
        self.assertEqual(len(body), 60000)
        self.assertTrue(body.startswith(b"\xff\xd8"))
        self.assertTrue(body.endswith(b"\xff\xd9"))

        # No size means full.
        status, headers, body2 = camera_get(self.cam, path)
        self.assertEqual(status, 200)
        self.assertEqual(len(body2), info["size"])

        pictures = sorted_pictures()
        with open(pictures[0], "rb") as f:
            source = f.read()
        status, headers, body = camera_get(self.cam, path + "?size=view")
        self.assertEqual(status, 200)
        self.assertEqual(headers["content-type"], "image/jpeg")
        self.assertEqual(body, source)

        status, headers, body = camera_get(self.cam, path + "?size=thumb")
        self.assertEqual(status, 200)
        self.assertEqual(headers["content-type"], "image/jpeg")
        self.assertTrue(body.startswith(b"\xff\xd8"))
        self.assertTrue(body.endswith(b"\xff\xd9"))
        self.assertNotEqual(body, source)

    def test_datetimes_unique_per_photo(self):
        seen = set()
        for i in range(6):
            path = "/v1/photos/%s/R%07d.JPG/info" % (
                "100RICOH" if i < 3 else "101RICOH",
                1001 + i,
            )
            status, headers, body = camera_get(self.cam, path)
            self.assertEqual(status, 200)
            seen.add(json.loads(body)["datetime"])
        self.assertEqual(len(seen), 6)

    def test_days(self):
        control_get(self.ctl, "/set?new=40&perDay=10")
        days = []
        for i in range(40):
            path = "/v1/photos/%s/R%07d.JPG/info" % ("100RICOH" if i < 20 else "101RICOH", 1001 + i)
            days.append(json.loads(camera_get(self.cam, path)[2])["datetime"][:10])
        self.assertEqual(days, sorted(days))
        self.assertEqual([days.count(d) for d in sorted(set(days))], [10, 10, 10, 10])

    def test_xs_size_padding_and_uniqueness(self):
        pictures = sorted_pictures()
        path = "/v1/photos/100RICOH/R0001002.JPG"
        status, headers, body = camera_get(self.cam, path + "?size=xs")
        self.assertEqual(status, 200)
        self.assertEqual(headers["content-type"], "image/jpeg")
        self.assertEqual(int(headers["content-length"]), 40000)
        self.assertEqual(len(body), 40000)
        self.assertTrue(body.startswith(b"\xff\xd8"))
        self.assertTrue(body.endswith(b"\xff\xd9"))

        # Walk the COM segments after SOI; none may hold an 0xFF byte.
        pos = 2
        segments = 0
        while pos + 4 <= len(body) and body[pos:pos + 2] == b"\xff\xfe":
            length = (body[pos + 2] << 8) | body[pos + 3]
            self.assertGreaterEqual(length, 3)
            payload = body[pos + 4:pos + 2 + length]
            self.assertEqual(len(payload), length - 2)
            self.assertNotIn(b"\xff", payload)
            pos += 2 + length
            segments += 1
        self.assertGreater(segments, 0)
        self.assertIn(b"100RICOH/R0001002.JPG", body[2:pos])
        with open(pictures[1], "rb") as f:
            source = f.read()
        # The source bytes after its SOI survive unchanged at the end.
        self.assertTrue(body.endswith(source[2:]))
        self.assertEqual(len(body), 40000)

        # A different photo has different padded bytes.
        other = "/v1/photos/100RICOH/R0001001.JPG"
        status, headers, body2 = camera_get(self.cam, other + "?size=xs")
        self.assertEqual(status, 200)
        self.assertEqual(len(body2), 40000)
        self.assertNotEqual(body2, body)

        full = camera_get(self.cam, path + "?size=full")[2]
        self.assertEqual(len(full), 60000)
        self.assertTrue(full.startswith(b"\xff\xd8"))
        self.assertTrue(full.endswith(b"\xff\xd9"))

    def test_dng_mov_and_unknown_photo_404(self):
        for path in (
            "/v1/photos/100RICOH/R0001001.DNG",
            "/v1/photos/101RICOH/R0009000.MOV",
            "/v1/photos/100RICOH/R0001001.DNG/info",
            "/v1/photos/100RICOH/R0009999.JPG",
        ):
            status, headers, body = camera_get(self.cam, path)
            self.assertEqual(status, 404, path)
            self.assertEqual(json.loads(body), {"errCode": 404, "errMsg": "Not Found"})

    def test_drop_after_two_then_offline_until_online(self):
        status, state = control_get(self.ctl, "/set?dropAfter=2")
        self.assertEqual(status, 200)
        self.assertTrue(state["online"])

        photo_a = "/v1/photos/100RICOH/R0001001.JPG"
        photo_b = "/v1/photos/100RICOH/R0001002.JPG"
        photo_c = "/v1/photos/100RICOH/R0001003.JPG"

        status, headers, body = camera_get(self.cam, photo_a + "?size=xs")
        self.assertEqual(status, 200)
        self.assertEqual(len(body), 40000)
        status, headers, body = camera_get(self.cam, photo_b + "?size=full")
        self.assertEqual(status, 200)
        self.assertEqual(len(body), 60000)

        raw = raw_get(self.cam, photo_c + "?size=xs")
        self.assertTrue(raw)
        status, headers, body = split_raw_http(raw)
        self.assertEqual(status, 200)
        self.assertEqual(headers["content-type"], "image/jpeg")
        self.assertEqual(int(headers["content-length"]), 40000)
        self.assertGreater(len(body), 15000)
        self.assertLess(len(body), 25000)

        status, state = control_get(self.ctl, "/state")
        self.assertFalse(state["online"])
        self.assertFalse(state["finished"])
        self.assertEqual(
            state["downloads"],
            {
                "100RICOH/R0001001.JPG": 1,
                "100RICOH/R0001002.JPG": 1,
            },
        )
        self.assertEqual(state["downloadsBySize"], {"xs": 1, "full": 1})

        # Offline: accepted and closed without an answer.
        self.assertEqual(raw_get(self.cam, "/v1/ping"), b"")

        status, state = control_get(self.ctl, "/set?online=1")
        self.assertTrue(state["online"])
        status, headers, body = camera_get(self.cam, photo_c + "?size=full")
        self.assertEqual(status, 200)
        self.assertEqual(len(body), 60000)
        status, state = control_get(self.ctl, "/state")
        self.assertEqual(state["downloadsBySize"], {"xs": 1, "full": 2})
        self.assertEqual(state["downloads"]["100RICOH/R0001003.JPG"], 1)

    def test_truncate_next_stays_online(self):
        status, state = control_get(self.ctl, "/set?truncateNext=1")
        self.assertEqual(status, 200)
        path = "/v1/photos/100RICOH/R0001001.JPG"
        raw = raw_get(self.cam, path + "?size=full")
        status, headers, body = split_raw_http(raw)
        self.assertEqual(status, 200)
        self.assertEqual(int(headers["content-length"]), 60000)
        self.assertGreater(len(body), 15000)
        self.assertLess(len(body), 45000)

        status, state = control_get(self.ctl, "/state")
        self.assertTrue(state["online"])
        self.assertEqual(state["downloads"], {})

        status, headers, body = camera_get(self.cam, path + "?size=full")
        self.assertEqual(status, 200)
        self.assertEqual(len(body), 60000)
        status, state = control_get(self.ctl, "/state")
        self.assertEqual(state["downloads"], {"100RICOH/R0001001.JPG": 1})

    def test_error_next_returns_json_under_http_200(self):
        control_get(self.ctl, "/set?errorNext=1")
        path = "/v1/photos/100RICOH/R0001001.JPG?size=xs"
        status, headers, body = camera_get(self.cam, path)
        self.assertEqual(status, 200)
        self.assertEqual(headers["content-type"], "image/jpeg")
        self.assertEqual(
            json.loads(body),
            {"errCode": 500, "errMsg": "Internal Server Error"},
        )

        # Only the next one errors.
        status, headers, body = camera_get(self.cam, path)
        self.assertEqual(status, 200)
        self.assertEqual(headers["content-type"], "image/jpeg")
        self.assertEqual(len(body), 40000)
        status, state = control_get(self.ctl, "/state")
        self.assertEqual(state["downloadsBySize"], {"xs": 1, "full": 0})

    def test_finish_goes_offline_and_reset_restores(self):
        status, headers, body = http_request(self.cam, "POST", "/v1/device/finish")
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body), {"errCode": 200, "errMsg": "OK"})

        status, state = control_get(self.ctl, "/state")
        self.assertFalse(state["online"])
        self.assertTrue(state["finished"])
        self.assertEqual(raw_get(self.cam, "/v1/props"), b"")

        status, state = control_get(self.ctl, "/reset")
        self.assertEqual(status, 200)
        self.assertTrue(state["online"])
        self.assertFalse(state["finished"])
        self.assertEqual(state["new"], 6)
        self.assertEqual(state["downloads"], {})
        self.assertEqual(state["downloadsBySize"], {"xs": 0, "full": 0})

        status, headers, body = camera_get(self.cam, "/v1/ping")
        self.assertEqual(status, 200)
        status, headers, body = camera_get(
            self.cam, "/v1/photos/100RICOH/R0001001.JPG?size=xs"
        )
        self.assertEqual(status, 200)
        self.assertEqual(len(body), 40000)

    def test_set_new_changes_listing_and_reset_restores_count(self):
        status, state = control_get(self.ctl, "/set?new=2")
        self.assertEqual(status, 200)
        self.assertEqual(state["new"], 2)
        status, headers, body = camera_get(self.cam, "/v1/photos")
        dirs = json.loads(body)["dirs"]
        names_by_dir = dict(
            (d["name"], list(d["files"])) for d in dirs
        )
        self.assertEqual(names_by_dir["100RICOH"], ["R0001001.DNG", "R0001001.JPG"])
        self.assertEqual(names_by_dir["101RICOH"], ["R0001002.JPG", "R0009000.MOV"])

        control_get(self.ctl, "/reset")
        status, headers, body = camera_get(self.cam, "/v1/photos")
        total = sum(len(d["files"]) for d in json.loads(body)["dirs"])
        self.assertEqual(total, 8)

    def test_size_smaller_than_source_uses_name_segment_only(self):
        srv = FakeCamera({"--size-full": "1000", "--size-xs": "500"})
        try:
            path = "/v1/photos/100RICOH/R0001001.JPG"
            status, headers, body = camera_get(srv.camera_port, path + "/info")
            self.assertEqual(status, 200)
            info = json.loads(body)
            pictures = sorted_pictures()
            with open(pictures[0], "rb") as f:
                source = f.read()
            expected = len(source) + 4 + len(b"GRFAKE:100RICOH/R0001001.JPG")
            self.assertEqual(info["size"], expected)

            status, headers, body = camera_get(srv.camera_port, path + "?size=full")
            self.assertEqual(status, 200)
            self.assertEqual(int(headers["content-length"]), expected)
            self.assertEqual(len(body), expected)
            self.assertTrue(body.startswith(b"\xff\xd8"))
            self.assertTrue(body.endswith(b"\xff\xd9"))
            self.assertIn(b"GRFAKE:100RICOH/R0001001.JPG", body)

            status, headers, body = camera_get(srv.camera_port, path + "?size=xs")
            self.assertEqual(status, 200)
            self.assertEqual(len(body), expected)
        finally:
            srv.stop()


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Just enough of the API for the UI tests, on http://localhost:8000. The token is the account:
"one" has one track, "several" has three, "old" has one in Apple Photos, "album-…" one of its own, "slow-…" too,
with uploads that take half a minute, and any other starts with nothing. Nothing is kept between runs."""
import json
import re
import struct
import time
import uuid
import zlib
from datetime import datetime, timedelta, timezone
from functools import lru_cache
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

YELLOW, CHALK, BLUE, RED, COAL = (245, 183, 0), (246, 244, 239), (27, 77, 161), (215, 38, 30), (20, 20, 20)
NOW = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


@lru_cache
def face(look):
    """A portrait as PNG, with the eyes always in the same place."""
    width, height = 300, 400
    skin, ground = [CHALK, YELLOW, BLUE][look % 3], [BLUE, CHALK, YELLOW, RED][look % 4]
    if skin == ground:
        ground = RED
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            head = ((x - 150) / (96 + 3 * look)) ** 2 + ((y - 196) / (112 + 3 * look)) ** 2 < 1
            eye = min((x - 108) ** 2, (x - 192) ** 2) + (y - 168) ** 2 < 17**2
            mouth = 254 < y and (x - 150) ** 2 + (y - 254) ** 2 < 30**2
            color = (COAL if eye or y < 120 + 4 * look else RED if mouth else skin) if head else ground
            if not head and y > 330 and abs(x - 150) < 70 + 9 * look:
                color = COAL
            rows += bytes(color)

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(bytes(rows))) + chunk(b"IEND", b"")


def track(name, subject, position, **more):
    return {
        "id": str(uuid.uuid5(uuid.NAMESPACE_DNS, name)), "name": name, "subject": subject, "storage": "and_encore_cloud",
        "guides": {"center_x": 0.5, "eyes_y": 0.42, "mouth_y": 0.64, "visible": True}, "timezone": "UTC",
        "role": "owner", "owner": {"id": 1, "name": "Ada"}, "members_count": 1, "position": position, "notify_new_clips": True,
        "reminder": {"mode": "random", "at": None, "from": "09:00", "until": "20:00", "weekdays": []},
    } | more


def clip(track_id, days_ago, look):
    day = datetime.now(timezone.utc).date() - timedelta(days=days_ago)
    return {
        "id": str(uuid.uuid5(uuid.UUID(track_id), str(days_ago))), "track_id": track_id, "filmed_on": day.isoformat(),
        "captured_at": f"{day}T08:00:00Z", "source": "camera", "uploaded_by": 1, "content_type": "image/png",
        "device_ref": None, "note": None, "has_blob": True, "updated_at": NOW, "deleted_at": None,
        "download_url": f"http://localhost:8000/face/{look % 12}.png",
        "alignment": {"left_eye": {"x": 0.36, "y": 0.42}, "right_eye": {"x": 0.64, "y": 0.42}, "mouth": {"x": 0.5, "y": 0.64},
                      "confidence": 0.9, "detector": "vision.face", "manual": False},
    }


def account(tracks, days):
    return {"tracks": tracks, "clips": {
        each["id"]: [clip(each["id"], ago, ago + offset) for ago in when] for offset, (each, when) in enumerate(zip(tracks, days))
    }}


ME, LUNA, REX = track("Me", "person", 0), track("Luna", "person", 1, members_count=3), track("Rex", "pet", 2)
OLD = track("Old", "person", 0, storage="clips")
ACCOUNTS = {
    "one": account([ME], [[ago for ago in range(1, 34) if ago not in (3, 11, 12)]]),
    "old": account([OLD], [range(1, 9)]),
    "several": account([ME, LUNA, REX], [range(1, 34), range(0, 22), range(0, 9)]),
}


class Handler(BaseHTTPRequestHandler):
    def answer(self, body, kind="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def handle_any(self):
        sent = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        path = self.path.split("?")[0].removeprefix("/api/v1/").strip("/").split("/")
        if path[0] == "face":
            return self.answer(face(int(path[1].removesuffix(".png"))), "image/png")
        token = self.headers["Authorization"].removeprefix("Bearer ")
        mine = ACCOUNTS.setdefault(token, account([ME], [range(1, 9)]) if token.startswith(("album", "slow")) else account([], []))
        match (self.command, path):
            case ("GET", ["me"]):
                self.answer({"id": 1, "name": "Ada", "email": "ada@example.com"})
            case ("GET", ["tracks"]):
                self.answer(mine["tracks"])
            case ("POST", ["tracks"]):
                new = track("", "person", 0) | json.loads(sent)
                mine["tracks"].append(new)
                mine["clips"][new["id"].lower()] = []
                self.answer(new)
            case ("PATCH", ["tracks", which]):
                changed = next(each for each in mine["tracks"] if each["id"].lower() == which) | json.loads(sent)
                mine["tracks"] = [changed if each["id"].lower() == which else each for each in mine["tracks"]]
                self.answer(changed)
            case ("GET", ["tracks", which, "clips"]):
                self.answer({"data": mine["clips"][which], "next_cursor": None})
            case ("POST", ["tracks", which, "clips"]):
                if token.startswith("slow"):
                    time.sleep(30)
                if self.headers["Content-Type"].startswith("multipart"):
                    fields = re.findall(rb'name="(\w+)"\r\n\r\n([^\r]*)', sent)
                    new = clip(which, 0, 0) | {name.decode(): value.decode() for name, value in fields}
                else:
                    new = clip(which, 0, 0) | {"has_blob": False, "download_url": None, "alignment": None} | json.loads(sent)
                mine["clips"][which].append(new)
                self.answer(new)
            case ("GET", ["tracks", _, "members"]):
                self.answer([{"id": 1, "user": {"id": 1, "name": "Ada"}, "role": "owner", "joined_at": NOW}])
            case ("GET", ["inbox"]):
                self.answer({"data": []})
            case _:
                self.answer([])

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = handle_any


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", 8000), Handler).serve_forever()

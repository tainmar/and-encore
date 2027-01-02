#!/usr/bin/env python3
"""Just enough of the API for the UI tests, on http://localhost:8000. The token is the account: "one" has one track,
"several" has three, "album-…" one of its own, "slow-…" too with uploads that take half a minute, and any other
starts with nothing. Nothing is kept between runs."""
import json
import pathlib
import re
import time
import uuid
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

NOW = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
# Drawn by make-clips.py.
CLIPS = pathlib.Path(__file__).parent / "clips"


def track(name, position, **more):
    return {
        "id": str(uuid.uuid5(uuid.NAMESPACE_DNS, name)), "name": name, "storage": "and_encore_cloud",
        "clip_ms": 1500, "timezone": "UTC",
        "role": "owner", "owner": {"id": 1, "name": "Ada"}, "members_count": 1, "position": position, "notify_new_clips": True,
        "reminder": {"mode": "random", "at": None, "from": "09:00", "until": "20:00", "weekdays": []},
    } | more


def clip(track_id, days_ago, look):
    day = datetime.now(timezone.utc).date() - timedelta(days=days_ago)
    return {
        "id": str(uuid.uuid5(uuid.UUID(track_id), str(days_ago))), "track_id": track_id, "filmed_on": day.isoformat(),
        "captured_at": f"{day}T08:00:00Z", "source": "camera", "uploaded_by": 1, "content_type": "video/mp4",
        "device_ref": None, "duration_ms": 1500, "width": 540, "height": 960, "note": None, "has_blob": True, "updated_at": NOW, "deleted_at": None,
        "download_url": f"http://localhost:8000/clips/{look % 6}.mp4", "strip_url": f"http://localhost:8000/clips/{look % 6}.jpg",
    }


def account(tracks, days):
    return {"tracks": tracks, "clips": {
        each["id"]: [clip(each["id"], ago, ago + offset) for ago in when] for offset, (each, when) in enumerate(zip(tracks, days))
    }}


ME, LUNA, REX = track("Me", 0), track("Luna", 1, members_count=3), track("Rex", 2)
# By token and day: a run that goes past midnight must still have clips of today.
ACCOUNTS = {}


def new_account(token):
    if token == "one":
        return account([ME], [[ago for ago in range(1, 34) if ago not in (3, 11, 12)]])
    if token == "several":
        return account([ME, LUNA, REX], [range(1, 34), range(0, 22), range(0, 9)])
    return account([ME], [range(1, 9)]) if token.startswith(("album", "slow")) else account([], [])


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
        if path[0] == "clips":
            file = CLIPS / pathlib.Path(path[1]).name
            return self.answer(file.read_bytes(), "video/mp4" if file.suffix == ".mp4" else "image/jpeg")
        token = self.headers["Authorization"].removeprefix("Bearer ")
        key = (token, datetime.now(timezone.utc).date())
        if key not in ACCOUNTS:
            ACCOUNTS[key] = new_account(token)
        mine = ACCOUNTS[key]
        match (self.command, path):
            case ("GET", ["me"]):
                self.answer({"id": 1, "name": "Ada", "email": "ada@example.com"})
            case ("GET", ["tracks"]):
                self.answer(mine["tracks"])
            case ("POST", ["tracks"]):
                new = track("", 0) | json.loads(sent)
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
                    new = clip(which, 0, 0) | {"has_blob": False, "download_url": None, "strip_url": None} | json.loads(sent)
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

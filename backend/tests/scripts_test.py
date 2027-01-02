"""The scripts agents run on their own machine: docs/make-video.py and docs/cut-clips.py.

    python3 -m unittest tests/scripts_test.py
"""

import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
DOCS = os.path.join(HERE, "..", "docs")
FIXTURES = os.path.join(HERE, "fixtures")


def script(name, *arguments, cwd=None):
    return subprocess.run([sys.executable, os.path.join(DOCS, name), *arguments], capture_output=True, text=True, cwd=cwd)


def probe(path):
    command = ["ffprobe", "-v", "error", "-show_entries", "format=duration:format_tags:stream=codec_type,codec_name,width,height,nb_frames", "-of", "json", path]
    found = json.loads(subprocess.run(command, check=True, capture_output=True, text=True).stdout)
    streams = {stream["codec_type"]: stream for stream in found["streams"]}
    return float(found["format"]["duration"]), streams, found["format"].get("tags", {})


class MakeVideo(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        os.mkdir(self.path("clips"))

    def path(self, name):
        return os.path.join(self.folder.name, name)

    def export(self, *clips):
        listed = []
        for number, (fixture, size) in enumerate(clips, 1):
            name = f"clips/{number:05}_2025-03-{number:02}{os.path.splitext(fixture)[1]}"
            os.symlink(os.path.join(FIXTURES, fixture), self.path(name))
            listed.append({"file": name, "filmed_on": f"2025-03-{number:02}", "captured_at": "2025-03-01T10:00:00Z", "duration_ms": 1500, "width": size[0], "height": size[1], "note": None})
        with open(self.path("clips.json"), "w") as file:
            json.dump({"track": {"name": "Rex"}, "clips": listed}, file)

    def test_joins_clips_of_every_kind(self):
        # With sound, without, lying down, turned, and HEVC: 1.5 + 1.5 + 1.5 + 1.2 seconds.
        self.export(("clip.mp4", (180, 320)), ("wide.mp4", (320, 180)), ("turned.mov", (180, 320)), ("hevc.mov", (180, 320)))
        done = script("make-video.py", self.folder.name, "-o", self.path("film.mp4"))
        self.assertEqual(done.returncode, 0, done.stderr)
        length, streams, _ = probe(self.path("film.mp4"))
        self.assertEqual((streams["video"]["width"], streams["video"]["height"]), (180, 320))
        self.assertEqual(streams["video"]["nb_frames"], str(45 * 3 + 36))
        self.assertAlmostEqual(length, 5.7, delta=0.05)
        self.assertEqual(streams["audio"]["codec_name"], "aac")

    def test_even_rhythm_dates_and_music(self):
        self.export(("clip.mp4", (180, 320)), ("wide.mp4", (320, 180)))
        done = script(
            "make-video.py", self.folder.name, "-o", self.path("film.mp4"),
            "--seconds", "1", "--size", "360x640", "--dates", "--music", os.path.join(FIXTURES, "sound.mp4"),
        )
        self.assertEqual(done.returncode, 0, done.stderr)
        length, streams, _ = probe(self.path("film.mp4"))
        self.assertEqual((streams["video"]["width"], streams["video"]["height"], streams["video"]["nb_frames"]), (360, 640, "60"))
        self.assertAlmostEqual(length, 2, delta=0.05)

    def test_skips_what_it_cannot_read_and_says_so(self):
        self.export(("clip.mp4", (180, 320)), ("strip.jpg", (180, 320)))
        with open(self.path("clips/00003.mp4"), "wb") as file:
            file.write(b"nothing")
        with open(self.path("clips.json")) as file:
            export = json.load(file)
        export["clips"][1]["file"] = "clips/00003.mp4"
        export["clips"].append({**export["clips"][0], "file": "clips/99999.mp4"})
        with open(self.path("clips.json"), "w") as file:
            json.dump(export, file)
        done = script("make-video.py", self.folder.name, "-o", self.path("film.mp4"))
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("1 of 3 clips are not here", done.stdout)
        self.assertIn("Skipped 00003.mp4", done.stdout)
        self.assertIn("1 clips, 1.5 seconds", done.stdout)


class CutClips(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = folder.name
        self.video = os.path.join(self.folder, "party.mov")
        command = ["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=24", "-f", "lavfi", "-i", "sine", "-t", "10", "-pix_fmt", "yuv420p"]
        # Half past midnight in Paris, when it is still the day before in UTC...
        command += ["-movflags", "use_metadata_tags", "-metadata", "com.apple.quicktime.creationdate=2024-07-15T00:30:00+0200"]
        command += ["-metadata", "com.apple.quicktime.location.ISO6709=+48.85+002.35/", self.video]
        subprocess.run(command, check=True)

    def cut(self, *arguments):
        done = script("cut-clips.py", self.video, *arguments, cwd=self.folder)
        with open(os.path.join(self.folder, "clips-to-add", "clips.json")) as file:
            return done, json.load(file)

    def test_cuts_the_moments_asked_for(self):
        done, clips = self.cut("--at", "4", "--at", "0:09.9", "--length", "1.2")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([clip["start"] for clip in clips], [3.4, 8.8])
        # The day where it was filmed, and the moment in UTC.
        self.assertEqual(clips[0]["filmed_on"], "2024-07-15")
        self.assertEqual(clips[0]["captured_at"], "2024-07-14T22:30:03.400Z")
        length, streams, tags = probe(os.path.join(self.folder, clips[0]["clip"]))
        self.assertAlmostEqual(length, 1.2, delta=0.05)
        self.assertEqual(streams["video"]["codec_name"], "h264")
        self.assertFalse([name for name in tags if "location" in name or "creation" in name])
        self.assertEqual(self.picture(clips[0]["strip"]), (512 * 3, 288))

    def picture(self, path):
        command = ["ffprobe", "-v", "error", "-show_entries", "stream=width,height", "-of", "csv=p=0", os.path.join(self.folder, path)]
        return tuple(int(side) for side in subprocess.run(command, check=True, capture_output=True, text=True).stdout.strip().split(","))

    def test_takes_one_every_so_often_and_always_the_same_ids(self):
        _, first = self.cut("--every", "3")
        _, again = self.cut("--every", "3")
        self.assertEqual([clip["start"] for clip in first], [0.75, 3.75, 6.75])
        self.assertEqual([clip["id"] for clip in first], [clip["id"] for clip in again])

    def test_says_what_is_missing(self):
        done = script("cut-clips.py", os.path.join(FIXTURES, "long.mp4"), cwd=self.folder)
        self.assertEqual(done.returncode, 1)
        self.assertIn("--date", done.stderr)
        done = script("cut-clips.py", os.path.join(FIXTURES, "long.mp4"), "--date", "2019-02-03", cwd=self.folder)
        self.assertEqual(done.returncode, 0, done.stderr)

    def test_sends_and_tries_again_when_told_to_wait(self):
        answers, received = [429, 201], []

        class Server(BaseHTTPRequestHandler):
            def do_POST(self):
                received.append(self.rfile.read(int(self.headers["content-length"])))
                self.send_response(answers[min(len(received), 2) - 1])
                self.send_header("retry-after", "0")
                self.end_headers()

            def log_message(self, *_):
                pass

        server = HTTPServer(("127.0.0.1", 0), Server)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.shutdown)
        done, clips = self.cut("--note", "@home", "--upload", f"http://127.0.0.1:{server.server_port}/")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(len(received), 2)
        for part in (b'name="clip"', b'name="strip"', b"2024-07-15", b"@home", clips[0]["id"].encode()):
            self.assertIn(part, received[1])


if __name__ == "__main__":
    unittest.main()

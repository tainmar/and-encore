#!/usr/bin/env python3
"""Cut 1 to 2 second clips out of longer videos for "& encore", and send them.

    python3 cut-clips.py holiday.mov --at 12.5 --at 1:04          # these moments
    python3 cut-clips.py *.MOV                                     # the middle of each video
    python3 cut-clips.py party.mp4 --every 30 --length 1.2         # a moment every 30 seconds
    python3 cut-clips.py *.MOV --upload "UPLOAD_URL"               # the same, and send them

Writes clips and strips (beginning, middle and end side by side) into ./clips-to-add, with a list in
clips.json. Nothing is sent without --upload, whose link comes from the add_clips tool. Running it again
with the same files and moments never adds a clip twice. Needs ffmpeg and curl.
"""

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time
import uuid
from datetime import date, datetime, timedelta, timezone

NAMESPACE = uuid.UUID("3b9d7a52-0c36-4b0e-9f4e-2f1f6a3f9b10")
FPS = 30


def main():
    options = parse_options()
    for tool in ("ffmpeg", "ffprobe") + (("curl",) if options.upload else ()):
        if not shutil.which(tool):
            sys.exit(f"{tool} is missing. Install it, then run this again.")
    os.makedirs(options.folder, exist_ok=True)

    clips, problems = [], []
    for video in options.videos:
        try:
            clips += cut(video, options)
        except (subprocess.CalledProcessError, ValueError, KeyError, OSError) as error:
            reason = (getattr(error, "stderr", None) or str(error)).strip().splitlines()
            problems.append(f"{video}: {reason[-1] if reason else 'unreadable'}")
    with open(os.path.join(options.folder, "clips.json"), "w", encoding="utf-8") as file:
        json.dump(clips, file, indent=2)
    print(f"{len(clips)} clips in {options.folder}")

    if options.upload:
        sent = 0
        for clip in clips:
            problem = send(clip, options)
            if problem:
                problems.append(f"{clip['clip']}: {problem}")
            else:
                sent += 1
        print(f"{sent} of {len(clips)} sent.")
    for problem in problems:
        print(f"Problem with {problem}", file=sys.stderr)
    if problems:
        sys.exit(1)


def parse_options():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("videos", nargs="+")
    parser.add_argument("--at", action="append", type=moment, help="the middle of a clip, in seconds or as M:SS or H:MM:SS. Can be repeated")
    parser.add_argument("--every", type=float, help="a clip every so many seconds, from the first half interval on")
    parser.add_argument("--length", type=float, default=1.5, help="seconds, 1 to 2 (default 1.5)")
    parser.add_argument("--date", type=date.fromisoformat, help="YYYY-MM-DD, for videos that don't say when they were filmed")
    parser.add_argument("--note", help="up to 500 characters, for every clip")
    parser.add_argument("--folder", default="clips-to-add", help="where to write (default: clips-to-add)")
    parser.add_argument("--upload", metavar="URL", help="the upload_url from add_clips")
    options = parser.parse_args()
    if not 1 <= options.length <= 2:
        parser.error("--length must be between 1 and 2")
    if options.at and options.every:
        parser.error("use --at or --every, not both")
    if options.every is not None and options.every < options.length:
        parser.error("--every must be at least --length")
    return options


def moment(text):
    try:
        parts = [float(part) for part in text.split(":")]
    except ValueError:
        parts = []
    if not 1 <= len(parts) <= 3 or min(parts) < 0:
        raise argparse.ArgumentTypeError("use seconds, M:SS or H:MM:SS")
    return sum(part * 60**place for place, part in enumerate(reversed(parts)))


def cut(video, options):
    found = probe(video)
    length = float(found["format"]["duration"])
    if length < 1:
        raise ValueError(f"it lasts {length:.1f} seconds; a clip needs at least 1")
    started, day_of = filmed(found, video, options)
    kept = round(min(options.length, length) * FPS) / FPS

    if options.at:
        middles = options.at
    elif options.every:
        middles = [options.every * (turn + 0.5) for turn in range(int(length / options.every) + 1)]
        middles = [middle for middle in middles if middle <= length - kept / 2] or [length / 2]
    else:
        middles = [length / 2]

    source = fingerprint(video)
    clips = []
    for middle in middles:
        if middle > length:
            raise ValueError(f"there is nothing at {middle:g} seconds: it lasts {length:.1f}")
        start = min(max(0, middle - kept / 2), max(0, length - kept))
        name = str(uuid.uuid5(NAMESPACE, f"{source}:{start:.3f}:{kept:.3f}"))
        clip, strip = (os.path.join(options.folder, name + end) for end in (".mp4", ".jpg"))
        encode(video, start, kept, clip)
        draw_strip(clip, kept, strip)
        at = started + timedelta(seconds=start)
        clips.append({
            "id": name,
            "clip": clip,
            "strip": strip,
            "filmed_on": day_of(at).isoformat(),
            "captured_at": at.astimezone(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z"),
            "from": video,
            "start": round(start, 3),
            "seconds": round(kept, 3),
        })
    return clips


def filmed(found, video, options):
    """When it started, and how to get the calendar day where it was filmed."""
    tags = {name.lower(): value for name, value in found["format"].get("tags", {}).items()}
    # iPhones write local time with its offset here; creation_time is always UTC...
    for name in ("com.apple.quicktime.creationdate", "creation_time"):
        try:
            when = datetime.fromisoformat(tags[name].replace("Z", "+00:00"))
        except (KeyError, ValueError):
            continue
        if when.year < 1980:  # Files that have no date say 1904 or 1970...
            continue
        if options.date:
            when = when.replace(year=options.date.year, month=options.date.month, day=options.date.day)
        if name == "creation_time":
            return when, lambda at: options.date or at.astimezone().date()
        return when, lambda at: options.date or at.date()
    if not options.date:
        raise ValueError("it doesn't say when it was filmed. Give the day with --date")
    # Noon, then in the order of the files...
    place = options.videos.index(video)
    noon = datetime.combine(options.date, datetime.min.time(), timezone.utc) + timedelta(hours=12, seconds=place)
    return noon, lambda at: options.date


def encode(video, start, kept, path):
    """Encoded again on purpose: a cut that copies the stream keeps hidden seconds in the file."""
    run(
        ["ffmpeg", "-v", "error", "-nostdin", "-y", "-ss", f"{start:.3f}", "-i", video, "-map", "0:v:0", "-map", "0:a:0?"]
        # No location, no device name: clips can be shared...
        + ["-map_metadata", "-1", "-map_chapters", "-1", "-t", f"{kept:.3f}"]
        + ["-vf", f"fps={FPS},scale='if(gt(iw,ih),min(1920,iw),-2)':'if(gt(iw,ih),-2,min(1920,ih))',scale=trunc(iw/2)*2:trunc(ih/2)*2,setsar=1,format=yuv420p"]
        + ["-c:v", "libx264", "-preset", "medium", "-crf", "20", "-maxrate", "40M", "-bufsize", "40M"]
        + ["-c:a", "aac", "-b:a", "160k", "-ar", "48000", "-ac", "2", "-movflags", "+faststart", path]
    )


def draw_strip(clip, kept, path):
    last = round(kept * FPS) - 1
    frames = "+".join(f"eq(n\\,{number})" for number in (0, last // 2, last - 1))
    run(
        ["ffmpeg", "-v", "error", "-nostdin", "-y", "-i", clip, "-frames:v", "1", "-q:v", "4"]
        + ["-vf", f"select='{frames}',scale=512:512:force_original_aspect_ratio=decrease,tile=3x1", path]
    )


def send(clip, options):
    command = ["curl", "-sS", "-H", "Accept: application/json", "-w", "\n%{http_code} %header{retry-after}", "--max-time", "600"]
    command += ["-F", f"clip=@{clip['clip']};type=video/mp4", "-F", f"strip=@{clip['strip']};type=image/jpeg"]
    for name in ("id", "filmed_on", "captured_at"):
        command += ["--form-string", f"{name}={clip[name]}"]
    if options.note:
        command += ["--form-string", f"note={options.note}"]
    command.append(options.upload)
    answer = ""
    for attempt in range(5):
        done = subprocess.run(command, capture_output=True, text=True)
        body, _, status = done.stdout.rpartition("\n")
        code, _, wait = status.partition(" ")
        if code.startswith("2"):
            return None
        answer = body.strip()[:300] or done.stderr.strip() or f"HTTP {code}"
        if code not in ("000", "429", "500", "502", "503", "504"):
            break
        time.sleep(int(wait) if wait.strip().isdigit() else 2**attempt)
    return answer


def fingerprint(path):
    """The same for the same file, wherever it is: the size, the beginning and the end."""
    size = os.path.getsize(path)
    digest = hashlib.sha256(str(size).encode())
    with open(path, "rb") as file:
        digest.update(file.read(1 << 20))
        file.seek(max(0, size - (1 << 20)))
        digest.update(file.read())
    return digest.hexdigest()


def probe(path):
    command = ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "format=duration:format_tags:stream=codec_type"]
    found = json.loads(run([*command, "-of", "json", path]).stdout)
    if not found.get("streams"):
        raise ValueError("it has no video")
    return found


def run(command):
    return subprocess.run(command, check=True, capture_output=True, text=True)


if __name__ == "__main__":
    main()

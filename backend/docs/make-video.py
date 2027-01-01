#!/usr/bin/env python3
"""Join an "& encore" export into one film: every clip after the other, in order.

The film has the shape most clips have. A clip of another shape is shown whole, over a blurred
copy of itself.

    python3 make-video.py -o film.mp4 --seconds 1 --dates --music song.mp3

Works on the folder it was unpacked into, next to clips.json. An export in several zips must be
unpacked into one folder first. Needs ffmpeg; --dates also needs Pillow (`pip install pillow`).
Nothing is sent anywhere.
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from datetime import date

FPS = 30
RATE = 48000


def main():
    options = parse_options()
    for tool in ("ffmpeg", "ffprobe"):
        if not shutil.which(tool):
            sys.exit(f"{tool} is missing. Install ffmpeg, then run this again.")
    if options.dates:
        need_pillow()

    try:
        with open(os.path.join(options.folder, "clips.json"), encoding="utf-8") as file:
            listed = json.load(file)["clips"]
    except FileNotFoundError:
        sys.exit(f"No clips.json in {options.folder}. Unpack the export there first.")
    clips = [clip for clip in listed if os.path.isfile(path_of(clip, options))]
    if len(clips) < len(listed):
        print(f"{len(listed) - len(clips)} of {len(listed)} clips are not here. Unpack every zip of the export into this folder.")
    if not clips:
        sys.exit("There is no clip here, so there is no film.")

    size = options.size or usual_size(clips)
    with tempfile.TemporaryDirectory(prefix="and-encore-") as folder:
        jobs = [(number, clip, size, folder, options) for number, clip in enumerate(clips)]
        with ThreadPoolExecutor(max(1, (os.cpu_count() or 2) // 2)) as pool:
            pieces = list(pool.map(lambda job: prepare(*job), jobs))
        ready = [piece for piece, _ in pieces if piece]
        problems = [problem for _, problem in pieces if problem]
        for problem in problems[:10]:
            print(f"Skipped {problem}")
        if len(problems) > 10:
            print(f"...and {len(problems) - 10} more.")
        if not ready:
            sys.exit("No clip could be used, so there is no film.")
        join(ready, folder, options)
    print(f"{options.output}: {len(ready)} clips, {length_of(options.output):.1f} seconds, {size[0]}x{size[1]}.")


def parse_options():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    here = os.path.dirname(os.path.abspath(__file__))
    parser.add_argument("folder", nargs="?", default=here, help="the unpacked export (default: where this script is)")
    parser.add_argument("-o", "--output", default="film.mp4")
    parser.add_argument("--seconds", type=float, help="keep only the middle of each clip, for an even rhythm: 0.3 to 2 (default: whole clips)")
    parser.add_argument("--size", type=size_option, help="WIDTHxHEIGHT, for example 1080x1920 (default: the shape most clips have)")
    parser.add_argument("--dates", action="store_true", help="show each clip's date")
    parser.add_argument("--music", help="an audio file, looped to the length of the film, under the clips' own sound")
    parser.add_argument("--mute", action="store_true", help="leave out the clips' own sound")
    options = parser.parse_args()
    if options.seconds is not None and not 0.3 <= options.seconds <= 2:
        parser.error("--seconds must be between 0.3 and 2")
    if options.music and not os.path.isfile(options.music):
        parser.error(f"no such file: {options.music}")
    return options


def size_option(text):
    try:
        width, height = (int(side) for side in text.lower().split("x"))
    except ValueError:
        raise argparse.ArgumentTypeError("use WIDTHxHEIGHT, for example 1080x1920")
    if not (64 <= width <= 4096 and 64 <= height <= 4096):
        raise argparse.ArgumentTypeError("each side must be between 64 and 4096")
    return width // 2 * 2, height // 2 * 2


def path_of(clip, options):
    # The list comes from a download: never read outside the folder it was unpacked into.
    return os.path.join(options.folder, "clips", os.path.basename(clip["file"]))


def usual_size(clips):
    """The most common shape, as large as its largest clip, up to 1920."""
    shapes = Counter(round(clip["width"] / clip["height"], 2) for clip in clips)
    shape = shapes.most_common(1)[0][0]
    alike = [clip for clip in clips if round(clip["width"] / clip["height"], 2) == shape]
    largest = max(alike, key=lambda clip: clip["width"] * clip["height"])
    scale = min(1, 1920 / max(largest["width"], largest["height"]))
    return tuple(max(2, round(largest[side] * scale / 2) * 2) for side in ("width", "height"))


def prepare(number, clip, size, folder, options):
    """The same size, speed, colour and sound for all, so that they can be joined as they are."""
    source, piece = path_of(clip, options), os.path.join(folder, f"{number:05}.mov")
    try:
        found = probe(source)
        length = float(found["format"]["duration"])
        has_sound = any(stream["codec_type"] == "audio" for stream in found["streams"])
        kept = min(length, options.seconds or length)
        frames = max(1, round(kept * FPS))
        kept = frames / FPS
        start = max(0, (length - kept) / 2)

        width, height = size
        inputs = ["-ss", f"{start:.3f}", "-i", source]
        graph = [
            f"[0:v:0]fps={FPS}:start_time=0,setsar=1,split[behind][front]",
            f"[behind]scale={width}:{height}:force_original_aspect_ratio=increase,crop={width}:{height},"
            "scale=iw/8:ih/8,gblur=sigma=6,eq=brightness=-0.12," f"scale={width}:{height}[backdrop]",
            f"[front]scale={width}:{height}:force_original_aspect_ratio=decrease:force_divisible_by=2[whole]",
            "[backdrop][whole]overlay=(W-w)/2:(H-h)/2[shown]",
        ]
        last = "shown"
        if options.dates:
            label = os.path.join(folder, f"{number:05}.png")
            draw_date(date.fromisoformat(clip["filmed_on"]), size, label)
            inputs += ["-i", label]
            graph.append("[shown][1:v]overlay=0:0[dated]")
            last = "dated"
        # A clip can end on a picture that lasts longer than one frame...
        graph.append(f"[{last}]tpad=stop_mode=clone:stop_duration=1,trim=end_frame={frames},setpts=N/{FPS}/TB,format=yuv420p[video]")
        if has_sound and not options.mute:
            # Cutting in the middle of a sound clicks without a short fade...
            graph.append(
                f"[0:a:0]aresample={RATE}:async=1,aformat=channel_layouts=stereo,apad,atrim=end_sample={round(kept * RATE)},"
                f"afade=t=in:d=0.02,afade=t=out:st={kept - 0.03:.3f}:d=0.03[sound]"
            )
        else:
            graph.append(f"anullsrc=r={RATE}:cl=stereo,atrim=end_sample={round(kept * RATE)}[sound]")
        run(
            ["ffmpeg", "-v", "error", "-nostdin", "-y", *inputs, "-filter_complex", ";".join(graph)]
            + ["-map", "[video]", "-map", "[sound]", "-c:v", "libx264", "-preset", "veryfast", "-crf", "18"]
            + ["-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-video_track_timescale", "30000"]
            # Uncompressed until the end: AAC adds a little silence each time, which would add up...
            + ["-c:a", "pcm_s16le", piece]
        )
        return piece, None
    except (subprocess.CalledProcessError, KeyError, ValueError) as error:
        reason = (getattr(error, "stderr", None) or str(error)).strip().splitlines()
        return None, f"{os.path.basename(source)}: {reason[-1] if reason else 'unreadable'}"


def join(pieces, folder, options):
    listing = os.path.join(folder, "pieces.txt")
    with open(listing, "w", encoding="utf-8") as file:
        file.writelines(f"file '{os.path.basename(piece)}'\n" for piece in pieces)
    command = ["ffmpeg", "-v", "error", "-nostdin", "-y", "-f", "concat", "-safe", "0", "-i", listing]
    if options.music:
        command += ["-stream_loop", "-1", "-i", options.music]
        music = f"[1:a:0]aresample={RATE},aformat=channel_layouts=stereo[music]"
        mix = "[0:a][music]amix=inputs=2:duration=first:normalize=0:weights=1 0.7,alimiter=limit=0.95[sound]"
        command += ["-filter_complex", f"{music};{mix}", "-map", "0:v", "-map", "[sound]"]
    command += ["-c:v", "copy", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", options.output]
    try:
        run(command)
    except subprocess.CalledProcessError as error:
        sys.exit(f"ffmpeg could not write the film: {error.stderr.strip()}")


def probe(path):
    command = ["ffprobe", "-v", "error", "-show_entries", "format=duration:stream=codec_type", "-of", "json", path]
    return json.loads(run(command).stdout)


def length_of(path):
    return float(probe(path)["format"]["duration"])


def run(command):
    return subprocess.run(command, check=True, capture_output=True, text=True)


def need_pillow():
    global Image, ImageDraw, ImageFont
    try:
        from PIL import Image, ImageDraw, ImageFont
    except ImportError:
        sys.exit("--dates needs Pillow. Run: pip install pillow")


def draw_date(day, size, path):
    label = f"{day.day} {day:%B %Y}"
    picture = Image.new("RGBA", size)
    draw = ImageDraw.Draw(picture)
    font = ImageFont.load_default(size=round(min(size) * 0.045))
    edge = round(min(size) * 0.05)
    width = max(2, round(min(size) * 0.004))
    draw.text((edge, size[1] - edge), label, font=font, anchor="ls", fill="white", stroke_width=width, stroke_fill=(0, 0, 0, 150))
    picture.save(path)


if __name__ == "__main__":
    main()

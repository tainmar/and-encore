#!/usr/bin/env python3
"""Draws the clips that fake-server.py serves, and their strips. Needs Pillow and ffmpeg, which is why the results
are in the repository: the Mac that runs the UI tests has neither."""
import io
import math
import pathlib
import subprocess

from PIL import Image, ImageDraw

YELLOW, CHALK, BLUE, RED, COAL = (245, 183, 0), (246, 244, 239), (27, 77, 161), (215, 38, 30), (20, 20, 20)
WIDTH, HEIGHT, FRAMES = 540, 960, 45
OUT = pathlib.Path(__file__).parent / "clips"
GROUNDS = [BLUE, CHALK, YELLOW, RED, CHALK, BLUE]


def sun(draw, t):
    y = 620 - 380 * t
    draw.ellipse((120, y - 150, 420, y + 150), fill=YELLOW)
    draw.rectangle((0, 640, WIDTH, HEIGHT), fill=COAL)


def ball(draw, t):
    y = 700 - 420 * abs(math.sin(t * math.pi * 2))
    draw.rectangle((0, 820, WIDTH, HEIGHT), fill=BLUE)
    draw.ellipse((170, y - 90, 350, y + 110), fill=RED)


def wheel(draw, t):
    draw.ellipse((90, 300, 450, 660), fill=COAL)
    for spoke in range(3):
        a = math.pi * (t + spoke / 3)
        x, y = 160 * math.cos(a), 160 * math.sin(a)
        draw.line((270 - x, 480 - y, 270 + x, 480 + y), fill=CHALK, width=22)


def face(draw, t):
    x = 270 + 40 * math.sin(t * math.pi * 2)
    draw.ellipse((x - 180, 260, x + 180, 660), fill=CHALK)
    shut = 0.45 < t < 0.55
    for eye in (x - 70, x + 70):
        draw.ellipse((eye - 26, 420 + (20 if shut else 0), eye + 26, 472 - (20 if shut else 0)), fill=COAL)
    draw.pieslice((x - 60, 490, x + 60, 610), 0, 180, fill=BLUE)


def train(draw, t):
    for car in range(3):
        x = -400 + 900 * t + car * 260
        draw.rectangle((x, 420, x + 230, 600), fill=[RED, BLUE, YELLOW][car])
        for wheel_x in (x + 50, x + 180):
            draw.ellipse((wheel_x - 30, 580, wheel_x + 30, 640), fill=COAL)
    draw.rectangle((0, 640, WIDTH, 660), fill=COAL)


def flag(draw, t):
    draw.rectangle((110, 200, 130, 860), fill=CHALK)
    points = [(130 + x, 220 + 24 * math.sin(x / 50 - t * 4 * math.pi)) for x in range(0, 330, 10)]
    draw.polygon(points + [(x, y + 220) for x, y in reversed(points)], fill=YELLOW)


def main():
    OUT.mkdir(exist_ok=True)
    for index, scene in enumerate([sun, ball, wheel, face, train, flag]):
        frames = []
        for number in range(FRAMES):
            image = Image.new("RGB", (WIDTH, HEIGHT), GROUNDS[index])
            scene(ImageDraw.Draw(image), number / FRAMES)
            frames.append(image)
        raw = b"".join(frame.tobytes() for frame in frames)
        subprocess.run(
            ["ffmpeg", "-loglevel", "error", "-y", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{WIDTH}x{HEIGHT}", "-r", "30", "-i", "-",
             "-c:v", "libx264", "-crf", "26", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(OUT / f"{index}.mp4")],
            input=raw, check=True)
        strip = Image.new("RGB", (3 * 270, 480))
        for place, number in enumerate((0, FRAMES // 2, FRAMES - 1)):
            strip.paste(frames[number].resize((270, 480)), (270 * place, 0))
        buffer = io.BytesIO()
        strip.save(buffer, "JPEG", quality=80)
        (OUT / f"{index}.jpg").write_bytes(buffer.getvalue())


if __name__ == "__main__":
    main()

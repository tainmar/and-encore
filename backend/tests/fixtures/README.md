Small real files, so that the tests read what a phone or ffmpeg writes. To make them again, from this folder:

```bash
V="-f lavfi -i testsrc2=s=180x320:r=30"; A="-f lavfi -i sine=440:r=48000"
ffmpeg $V $A -t 1.5 -c:v libx264 -crf 38 -pix_fmt yuv420p -c:a aac -b:a 24k clip.mp4
ffmpeg $V -t 3 -c:v libx264 -crf 40 -g 90 -pix_fmt yuv420p long.mp4
ffmpeg -ss 1 -i long.mp4 -t 1.5 -c copy stream-copy.mp4                      # holds more than it shows
ffmpeg $V -t 1.2 -c:v libx265 -crf 40 -tag:v hvc1 -pix_fmt yuv420p hevc.mov
ffmpeg $V -t 1.2 -c:v libx265 -crf 40 -tag:v hev1 -pix_fmt yuv420p hev1.mp4  # iPhones don't play this tag
ffmpeg $V -t 0.5 -c:v libx264 -crf 40 -pix_fmt yuv420p short.mp4
ffmpeg $A -t 1.5 -c:a aac -b:a 24k sound.mp4
ffmpeg -f lavfi -i testsrc2=s=320x180:r=30 -t 1.5 -c:v libx264 -crf 40 -pix_fmt yuv420p wide.mp4
ffmpeg -display_rotation 90 -i wide.mp4 -c copy turned.mov                   # as a phone held upright
ffmpeg -i clip.mp4 -vf "select='eq(n,0)+eq(n,22)+eq(n,43)',tile=3x1" -frames:v 1 -q:v 8 strip.jpg
```

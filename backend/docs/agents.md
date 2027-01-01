# & encore: guide for agents

& encore keeps video clips of 1 to 2 seconds, one or more a day per track (a person, a pet, a place, a
year), and plays them one after the other as a film. Treat people's clips as private: never publish them
or send them to another service unless they ask.

## Connect

Streamable HTTP MCP server at `https://<host>/api/mcp`. The person signs in with Apple in their browser
(OAuth 2.1, found through the server's `401` answer) and chooses what you may do. There is no key or
password to ask them for. They need an & encore account, which starts in the iPhone app.

If you can't add the server yourself, walk the person through it, one step at a time. Checked in December
2026; menus move, so trust what they see over this table:

| Assistant | Where the person adds it |
|---|---|
| Claude | claude.ai/customize/connectors → Add → Add custom connector. Sign-in method: OAuth. Then Connect. On a Team or Enterprise plan, an owner adds it first |
| ChatGPT | On the website only: chatgpt.com/plugins → + → Add custom MCP server. Authentication: OAuth. Then install it and pick it with @ in a new chat. OpenAI documents this for Business, Enterprise and Edu; other plans may not have it |
| Gemini | On the website only: gemini.google.com → Settings → Connected Apps → Add a custom app. Then pick it with @. Google documents this for adults in the US, in English, with a personal account and History on |
| Claude Code | `claude mcp add --transport http and-encore https://<host>/api/mcp`, then `claude mcp login and-encore` |
| Codex | `codex mcp add and-encore --url https://<host>/api/mcp`, then `codex mcp login and-encore` |
| Anything else | Look for "MCP", "connectors" or "custom apps" in its settings: a remote (streamable HTTP) server with OAuth, and no client ID or secret |

If the assistant or the person's plan can't add one, say so. Don't act as if you were connected.

| Tool | What it does |
|---|---|
| `list_tracks` | Tracks, how many clips and seconds, first and last day, where the files are |
| `list_clips` | A track's clips in order: day, time, length, size, note |
| `view_clips` | Shows up to 6 clips, each as one picture: beginning, middle and end side by side |
| `export_clips` | Prepares a period for download: every clip (default) or each day's first |
| `get_export` | Progress, then links to the zip files |
| `create_track` | A new track |
| `add_clips` | A link to send clips to |

The person can disconnect you in the app at any time. That also ends your exports and upload links.

## Look at clips, make films, process the stock

Unless a track is on & encore Cloud, its clips are on the person's phone or in their own cloud.
`export_clips` then sends them a request, and nothing is available until they approve it in the app. Ask
them to do so instead of polling. An export is erased after 24 hours, or as soon as the person stops it.

A finished export is one or more zips of up to about 500 MB. Their links work for anyone, so share them
with nobody but the person. Unpack them all into one folder:

```bash
curl -fsSo part.zip "$ZIP_URL" && python3 -m zipfile -e part.zip and-encore    # once per zip
```

- `clips/` holds the video files, numbered in playback order: `00001_2025-03-14.mp4` (or `.mov`). A missing
  number is a clip that was deleted, or that the phone could not find. A track on & encore Cloud gives the
  files as they were added, any other track copies of up to 1920 pixels.
- `clips.json` lists them in the same order: `track` with its `name`, and `clips`, each with `file`,
  `filmed_on`, `captured_at`, `duration_ms`, `width`, `height` and `note`. With it, the folder is ready for
  any editor or pipeline.
- `make-video.py` joins them into one MP4. Clips of another shape are shown whole, over a blurred copy of
  themselves. It needs ffmpeg, and Pillow for `--dates`:

```bash
python3 and-encore/make-video.py -o film.mp4 --seconds 1 --size 1080x1920 --dates --music song.mp3
```

`--seconds 1` keeps the middle second of each clip, for an even rhythm. Without it, clips play whole.

A download that stops halfway fails instead of leaving a zip that looks complete: start that zip again.

## Add clips

1. Find the track with `list_tracks`, and match its name with the person. The list includes tracks other
   people share with them: clips you add there are credited to them, so confirm first. If there is no
   such track, make one with `create_track`.
2. Call `add_clips`. It gives an `upload_url` for that track, good for 24 hours.
3. Cut and send.

### Out of longer videos

`cut-clips.py` does all of it: it cuts, encodes, makes the strip, reads when the video was filmed, leaves out
where, and sends. It needs ffmpeg and curl.

```bash
curl -fsSO https://<host>/api/cut-clips.py
python3 cut-clips.py holiday.mov --at 12.5 --at 1:04                 # these moments, into ./clips-to-add
python3 cut-clips.py *.MOV --every 60                                # a moment every minute
python3 cut-clips.py holiday.mov --at 12.5 --upload "$UPLOAD_URL"    # the same, and send it
```

Without `--at` or `--every`, it takes the middle of each video. Nothing is sent without `--upload`, so you can
look at the strips in `clips-to-add` first and choose. To choose well, look at the video yourself (`ffmpeg -i
holiday.mov -vf fps=1,scale=480:-1 frame-%03d.jpg`) or ask the person: a good clip has one thing happening in it.
Most people would rather have 30 chosen moments than 600 automatic ones.

### Clips that are already cut

One per request:

```bash
curl -fsS "$UPLOAD_URL" -H "Accept: application/json" \
  -F clip=@clip.mp4 -F strip=@strip.jpg \
  -F filmed_on=2016-05-01 -F captured_at=2016-05-01T08:14:00Z -F id=$(uuidgen)
```

| Field | |
|---|---|
| `clip` | 1 to 2 seconds. MP4 or MOV, H.264 or HEVC tagged `hvc1`, 30 MB at most |
| `strip` | One JPEG, 1 MB at most: the clip's beginning, middle and end side by side. Without it, `view_clips` can't show the clip |
| `filmed_on` | Required. The calendar day it was filmed |
| `captured_at` | The exact moment. Keeps clips of the same day in the right order |
| `id` | A UUID you choose. Sending the same one again returns the stored clip instead of a duplicate |
| `note` | Up to 500 characters |

- Encode again when you cut. `ffmpeg -c copy` leaves the seconds you cut away inside the file, and it is refused.
- A day can hold **any number of clips**.
- Take `filmed_on` and `captured_at` from the video's own tags (`com.apple.quicktime.creationdate`, then
  `creation_time`, which is UTC), not from file modification dates.
- Derive `id` from the source file and the moment (a UUIDv5), so the whole import can be run again safely.
  `cut-clips.py` does.
- Check the result with `list_clips`.

If the track stores clips on & encore's servers, your upload lands there. Otherwise it waits in an inbox
until the person's iPhone copies it into their storage and deletes the server copy. Either way, tell them
to open the app once after a large import. Clips dated before yesterday send no notifications to the
other people on a shared track, so a large import stays quiet.

## Limits

- 120 tool calls a minute and 10,000 a day per person, and 120 uploads a minute. On `429`, wait for the
  `Retry-After` seconds, then continue. Don't send more than about 2 uploads at a time.
- You cannot delete anything, change settings or invite people. Those need the app.

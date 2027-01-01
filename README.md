# & encore

A clip a day (or as many as you like), played back as a timelapse. Several tracks (you, a kid, the dog), each with its own
reminder schedule, alignment guides and storage choice. Users can connect an AI agent, which looks at
their clips, makes videos from them (MCP), or backfills years of old ones.

```
backend/   Laravel Rust (0.2.0, beta) API, deployable to Railway
ios/       SwiftUI app (iOS 17+), project generated with XcodeGen
  AndEncoreKit/   platform-free logic: models, API client, reminder planner, alignment math
```

## How it fits together

| Concern | Where it lives | Why |
|---|---|---|
| Accounts | Sign in with Apple → server issues a device token (`aad_…`) | No passwords. App Store requires account deletion: `DELETE /api/v1/me` |
| Tracks + clip index | Postgres | Lets agents see which days exist; follows the user across devices. **No per-day limit**: a day holds any number of clips, ordered by capture time |
| Pixels | Per track: **iCloud** (user's private CloudKit DB), **& encore Cloud** (S3-compatible bucket), or **Google Drive** (`drive.file` scope, REST + PKCE, no SDK; hidden until it is configured) | Only & encore Cloud puts images on our servers |
| Copies in Apple Photos | Optional, per track and per phone, off by default: each clip taken with the camera is also added to an album. That takes full access to Clips; with less, the clip goes to the library without an album | An extra to browse and manage. The app never reads it back, so deleting it there loses nothing |
| Playback copies | On-device cache (1440 px JPEGs) | Playing 3,000 frames straight from ClipKit/CloudKit/Drive would stall |
| Looking at a clip | A tap opens it full screen: pinch or double tap to zoom, swipe sideways for the others, swipe down to close. The playback copy shows at once, then the original replaces it | Only the original of the clip on screen is loaded, at 4096 px at most, so memory stays low |
| First run | Three posters, the first clip, why reminders, and only then Sign in with Apple. No form: the clip makes the track ("Me" for a selfie, "My pet" for a cat or dog), with a random reminder and iCloud storage. With one track, its screen is the home screen; a second one is offered after three days of clips | The track and its clip wait on the phone (`Milestones`, `Outbox`) until there is an account, so closing the app halfway loses nothing |
| Look | Bauhaus: taking is the blue circle, a clip the red square, playing the yellow triangle, everywhere. Futura, square corners. All of it in `ios/AndEncore/Design` | Kandinsky's shapes and colours, for an app that does three things |
| Reminders | Local notifications, planned on device by `ReminderPlanner`; per person on shared tracks (a new member starts from the owner's) | No push server. Random between 9:00 and 20:00 unless changed (another window, a fixed time, some weekdays). iOS asks its question once, so it comes after the app has explained reminders. Tapping one opens the camera; random times are derived from a hash of (track, day), so they don't reshuffle on every launch. Today's reminder is cancelled once that day has at least one clip |
| Camera from outside the app | A long press on the icon offers up to four tracks by name. On iOS 18 and later there is a button for the Lock Screen, Control Center and the Action button. While the phone is locked it opens `ios/LockedCamera`, which takes clips **without unlocking**; otherwise it opens the app's camera. iOS 17 has no such button, so there it is a Lock Screen widget that opens the app after Face ID | iOS runs the locked camera apart from the app: no network, no app storage, no earlier clips to line up with. It gets the tracks' names, guides and last days as the intent's context (4 KB). Each clip is saved the moment it is taken; the app fetches it the next time it opens, copies it to its own folder (`LooseClips`), and only then lets iOS delete it. A clip whose track is unknown or gone is never dropped: the app asks whose it is. Until the app is opened, that day's reminder can still come |
| Guides | Per track: vertical center line + eye line + mouth line, set by dragging under Customize | Shown on the camera with an onion skin of the last frame |
| Playback | Every clip in capture order, or **one per day** (the day's first well-aligned shot) for a steady rhythm | Only offered when some day has several clips |
| Video | Made on the phone and shared from there: speed, one per day or every clip, the clips' own shape or 9:16, faces lined up or not, dates or not | Nothing is uploaded, and it costs the server nothing |
| Alignment | Vision on device (face landmarks for people, animal body pose for pets) → eye positions stored on the clip → similarity transform at playback/export. The frame comes from the clips: their median shape, and the median face, widened until 9 in 10 clips of that shape are whole (by a quarter at most). What a clip doesn't cover shows its own colours, blurred. The full-screen shape (9:16) fills the frame instead | Non-destructive: originals are never rewritten, and imported clips get aligned too |
| Connecting an agent | OAuth 2.1, built into the API: the person gives their agent the address `/api/mcp`, a browser opens, they sign in with Apple and choose Connect. The server follows the MCP authorization spec of 2026-07-28 (protected resource metadata, client ID metadata documents, PKCE, `resource`, `iss`), and still offers dynamic registration for clients that need it. Access tokens last an hour; refresh tokens 90 days from their last use, replaced each time, and a copied one that is used again disconnects the agent | Nobody handles a key. Signing in on the website never creates an account: that starts in the app. The sign-in only counts in the browser that started it, so a link can't trick someone into connecting a stranger's agent |
| What an agent may do | Two scopes, shown on the page where the person agrees: `clips:read` and `clips:add`. An agent's token opens the MCP server and nothing else | Agents can't delete, change settings or invite people. 120 calls/min and 10k/day **per user** (more agents don't buy more quota). Disconnecting one in the app also ends its exports and upload links |
| Agent imports | The agent asks `add_clips` for a track's upload link (signed, 24 h) and sends one file per request; `/api/agents.md` explains how | Pictures are too big to pass through MCP messages. The link is tied to one track and one agent |
| Agent videos (MCP) | MCP server at `/api/mcp`. Tools: list tracks and clips, view up to 6 reduced pictures, export a period, create a track, add clips. A finished export gives signed links to zips (about 500 MB each, because Railway cuts a request after 15 minutes): the pictures in order, `clips.json`, and a script (Pillow + ffmpeg) that builds an MP4 with the app's own framing (`make-video.py` and `Framing.swift` have the same rules) | A zip works for any use, not only a video. It is made while it downloads, so nothing extra is stored or erased, and our server never renders video. Railway bills about $0.05 per GB sent, hence at most 60 zips an hour per address. The links expire after 24 h and die with the export or the connection |
| Exports of Clips/iCloud/Drive tracks | The server has no pixels for these, so the phone gets a push: "Claude is asking for clips". **Nothing is sent until the owner approves on the phone.** The app then sends 1440 px copies without metadata; the server erases them after 24 h (hourly tick), or at once when the owner stops the export, erases the clip, moves the track to another storage or disconnects the agent | New tracks default to iCloud, so without this the MCP server would have nothing to show most people. A connected agent alone can't pull pictures off a phone |
| Shared tracks | Owner sends an invite link (`https://and-encore.procrastination.land/join/ABCD-EFGH`) through the share sheet; it opens the app via Universal Links. Owner + contributors; contributors add clips and delete only their own | **& encore Cloud only**: nobody else can write to the owner's Clips/iCloud/Drive, so sharing moves the track there first (uploads every original, resumable). No email: Sign in with Apple hides most addresses, so invite-by-email couldn't match accounts |
| Recently Deleted | Deleting is a **soft delete**: the track/clip row gets `deleted_at` and is kept in the database for good, hidden everywhere. It can be restored for **7 days**. An hourly tick inside the web server (one replica at a time, via a cache lock) then erases the **stored images** and the personal details on the rows (note, face landmarks, device reference, and the track name, replaced by "Deleted track"), and sets `files_purged_at`; from then on restore answers 410. "Delete now" / "Delete all" erase the images at once | No cron service needed on Railway. Device-storage clips get `files_purged_at` at once, since the app also deletes the original in Clips/iCloud/Drive (Apple Photos keeps its own 30-day Recently Deleted). Account deletion is the exception: the user, their sign-ins and their rows are hard-deleted in the request, and their files right after, in the background (App Store 5.1.1(v), GDPR art. 17). `account_erasures` remembers only the user's number until the files are gone, so a crash or a deploy delays the erasing but can't cancel it: the hourly tick finishes it, and sweeps once more after an hour for uploads that were still arriving |
| Push | APNs from the backend (token auth, HTTP/2). A fresh clip on a shared track sends everyone else a silent push that cancels their reminder for today ("whoever is with them" took it), plus a "Ada added a clip" alert at most every 10 min per track, if they keep alerts on. Backfills older than yesterday notify no one | Reminders stay local notifications; push only coordinates between people |
| Agent uploads into a Clips/iCloud/Drive track | Land in a server **inbox**; the app copies them into the track's storage, then deletes the server copy | Keeps "my clips aren't on your server" true once the phone has synced |

## Backend

```bash
cd backend
cp .env.example .env                 # point DATABASE_URL at Postgres
cargo run -- key:generate
cargo run -- migrate
cargo run                            # http://127.0.0.1:8000
cargo test                           # needs Postgres; 69 tests
python3 tests/make_video_test.py      # needs ffmpeg and Pillow; 9 tests
```

Requires Rust ≥ 1.99. The `laravel` CLI is optional; `cargo run -- <command>` does the same thing.

API summary (all JSON, `Authorization: Bearer …`):

```
POST   /api/v1/auth/apple                         identity_token, name?, device_name → {token, user}
GET    /api/v1/me            DELETE /api/v1/me     DELETE /api/v1/auth/token
GET    /api/v1/tracks        POST /api/v1/tracks   GET|PATCH|DELETE /api/v1/tracks/{id}
GET    /api/v1/tracks/{id}/clips?from&to&changed_since&limit&cursor  → {data, next_cursor}
POST   /api/v1/tracks/{id}/clips                 multipart clip + filmed_on (+ captured_at, id); same id twice = no-op
GET|PATCH|DELETE /api/v1/tracks/{id}/clips/{clip}     DELETE = soft delete (7-day restore on cloud); ?permanently=true erases the image now
POST   /api/v1/tracks/{id}/moves                  the app copied every clip to another storage of the owner; {storage, device_refs}
POST   /api/v1/tracks/{id}/restore   POST /api/v1/tracks/{id}/clips/{clip}/restore
GET|DELETE /api/v1/recently-deleted              list with purges_at · erase every image now (rows stay soft-deleted)
DELETE /api/v1/tracks/{id}/clips/{clip}/blob    device confirms it moved an inbox clip
GET    /api/v1/inbox
GET    /api/v1/connections   DELETE /api/v1/connections/{id}      connected agents · disconnect one
PUT|DELETE /api/v1/auth/token/push                apns token (hex), sandbox
PUT    /api/v1/tracks/{id}/clips/{clip}/blob    owner uploads pixels when moving a track to & encore Cloud
GET|POST /api/v1/tracks/{id}/invites  DELETE …/invites/{invite}   owner; {expires_in_days?, max_uses?} → {code, url}
GET    /api/v1/tracks/{id}/members   DELETE …/members/{membership} owner removes / contributor leaves
GET    /api/v1/invites/{code}                     public preview: track name, owner first name, member count
POST   /api/v1/invites/{code}/accept              join (idempotent)
GET    /                                          the website (backend/docs/home.html)
GET    /.well-known/apple-app-site-association    GET /join/{code} (fallback page)
GET    /api/agents.md                             instructions written for agents
ANY    /api/mcp                                   MCP server (connected agents only): list_tracks, list_clips, view_clips, export_clips, get_export, create_track, add_clips
POST   /api/v1/tracks/{id}/imports/{connection}?signature=…  signed link from add_clips: multipart clip + filmed_on (+ captured_at, id, note)
GET    /.well-known/oauth-protected-resource      GET /.well-known/oauth-authorization-server   how an agent finds the sign-in
GET    /oauth/authorize      POST /oauth/apple    GET|POST /oauth/consent     the browser's part: Sign in with Apple, then Connect or Cancel
POST   /api/oauth/token      POST /api/oauth/register             the agent's part
GET    /api/v1/exports       DELETE /api/v1/exports/{id}          app: open requests for the phone's clips · decline, or erase the copies
POST   /api/v1/exports/{id}/approval              app: the owner said yes
PUT    /api/v1/exports/{id}/clips/{clip}        app: one temporary JPEG copy, or an empty body when the original is gone
GET    /api/v1/exports/{id}/zip/{first}/{last}?signature=…  signed link, no token: those pictures, clips.json, make-video.py
```

### Deploying to Railway

Live in Amsterdam since 28 December 2026: project `and-encore`, with the service `api`, Postgres and the bucket
`clips`. Still missing there: the push key (step 5), backups (7), the bucket rule (8) and
error reports (9).

1. New service from this repo, **root directory `/backend`** and the settings in `railway.toml`,
   which are set on the service itself: the `Dockerfile`, `migrate --force` before each deploy, a health check on `/up`.
   The cache names in the `Dockerfile` carry the service's ID; Railway refuses to build if they don't match.
2. Add a Postgres database and set `DATABASE_URL=${{Postgres.DATABASE_URL}}`.
3. Set `APP_KEY` (`cargo run -- key:generate --show`), `APP_URL=https://and-encore.procrastination.land`,
   `APPLE_AUDIENCES=<your bundle id>`, `APPLE_APP_IDS=<TEAMID>.<bundle id>`, `CACHE_STORE=database`,
   `SESSION_DRIVER=database`. Once the app is on the App Store, set `APP_STORE_URL` too: the website and the invite
   page then link to it.
   **Connecting agents** needs Sign in with Apple on the web. In Apple Developer → Identifiers, create a *Services ID*
   (for example `land.procrastination.and-encore.web`), turn on Sign in with Apple, and configure it with the app's
   App ID as primary, the domain `and-encore.procrastination.land` and the return URL
   `https://and-encore.procrastination.land/oauth/apple`. Then set `APPLE_WEB_CLIENT_ID` to that identifier. Without
   it, agents are told that connecting is unavailable; everything else works.
4. **Custom domain** `and-encore.procrastination.land`: add it to the Railway service, then create the two records
   it shows at your DNS provider: a CNAME named `and-encore` and a TXT named `_railway-verify.and-encore`. Without
   the TXT, Railway answers 404. Universal Links need HTTPS on exactly that host, with no redirect on
   `/.well-known/apple-app-site-association`.
5. **Push**: create an APNs key (Apple Developer → Keys, "Apple Push Notifications service"), then set
   `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_PRIVATE_KEY` (the `.p8` contents; `\n` escapes are fine) and
   `APNS_TOPIC=<bundle id>`. Without them everything works except pushes.
6. For & encore Cloud tracks (and so for every shared track), add a Railway Bucket and set `FILESYSTEM_DISK=s3` plus its
   `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_DEFAULT_REGION`, `AWS_BUCKET`, `AWS_ENDPOINT`,
   `AWS_USE_PATH_STYLE_ENDPOINT=false`. **Don't run on the local disk in production**: container disks are
   wiped on redeploy. The server refuses to boot in production without an S3 disk, `APP_KEY`, an https
   `APP_URL` and `APPLE_AUDIENCES`, and says which one is missing.
7. **Backups**: turn on daily backups for Postgres (Railway only does it by default on Pro). **Railway Buckets
   have no versioning and no backups yet**, so a clip deleted or overwritten by mistake in the bucket is gone.
   Accepted for now; it concerns only & encore Cloud tracks, which includes every shared one. Until Railway
   adds backups, the way to close the gap is a nightly copy to another provider (rclone in a Railway cron
   service). Keep deleted files there for about 30 days, never copy `exports/`, and say in the privacy policy
   that erased clips stay in backups that long.
8. **Safety net**: add a lifecycle rule on the bucket that deletes everything under `exports/` after 2 days.
   The server already erases those temporary copies after 24 hours; the rule covers a server that is down.
9. **Errors and traces**: set `SENTRY_DSN` (every logged error, 5xx, failed purge and rejected push is
   reported) and the `OTEL_*` variables from `.env.example` to send traces to Dash0. Logs are JSON on
   stderr, so Railway's log search can filter on fields.

## iOS

```bash
brew install xcodegen
cd ios && xcodegen && open AndEncore.xcodeproj
```

To run it on your own iPhone from Xcode, set your team (`DEVELOPMENT_TEAM` in `project.yml`).

### TestFlight

`.github/workflows/testflight.yml` builds, signs and uploads the app on every merge to `main` that changes
`ios/`, or by hand: GitHub → Actions → TestFlight → Run workflow. No Mac, certificate or provisioning profile to manage: Apple keeps the certificate (cloud signing).
The `AndEncoreKit` tests run first, on Linux: one of them stops the words Apple refuses in App Intents (ITMS-90626).
GitHub shows the button once the workflow is on `main`. Set up once:

1. **App ID** (developer.apple.com → Identifiers): first register the iCloud container
   `iCloud.land.procrastination.and-encore`, then the App ID `land.procrastination.and-encore` with **iCloud**
   (CloudKit, with that container assigned), **Push Notifications**, **Sign in with Apple** and
   **Associated Domains**. The two extensions have App IDs of their own, without any capability:
   `land.procrastination.and-encore.camera` and `land.procrastination.and-encore.widgets`.
2. **Storage in iCloud**: the schema is `ios/cloudkit-schema.ckdb`, and a test fails if the app saves a field it
   doesn't declare. TestFlight and App Store builds only see Production, so a clip saved to iCloud, the default
   storage, fails until the schema is there. To set it up or change it:
   - Once per Mac: create a management token (CloudKit Console → your account → Tokens), then
     `xcrun cktool save-token --type management`.
   - From `ios/`, run `xcrun cktool validate-schema`, then `xcrun cktool import-schema`, each with
     `--team-id <TEAMID> --container-id iCloud.land.procrastination.and-encore --environment development
     --file cloudkit-schema.ckdb`.
   - CloudKit Console → *Deploy Schema Changes*. Apple has no command for this one, and it can't be undone.
3. **App record** (App Store Connect → Apps → +): iOS, that bundle ID, any SKU.
4. **Key** (App Store Connect → Users and Access → Integrations → App Store Connect API → Team Keys): role
   **Admin**, which cloud signing requires. The `.p8` can be downloaded only once.
5. **GitHub secrets** (Settings → Secrets and variables → Actions): `APPLE_TEAM_ID`, `ASC_ISSUER_ID`,
   `ASC_KEY_ID`, `ASC_PRIVATE_KEY` (the whole `.p8` text), and `SENTRY_DSN` if you want crash reports.
6. **Testers** (App Store Connect → the app → TestFlight): an internal group with automatic distribution. Up to
   100 people from your App Store Connect team, no review by Apple. Anyone else needs an external group, whose
   first build Apple reviews.

The app talks to `https://and-encore.procrastination.land` and starts with a sign-in, so deploy the server first.

- **Server URL** comes from the build configuration (`ios/Config/*.xcconfig`): Debug talks to
  `http://localhost:8000`, Release to `https://and-encore.procrastination.land`. A Release build refuses any
  non-https URL in code, so a TestFlight build can't ship pointing at localhost.
- **Crash reports**: set `SENTRY_DSN` (in the xcconfig, or on the `xcodebuild` line in CI). Empty = off.
  No PII, screenshots or view hierarchy are sent.
- **Google Drive** appears as a storage choice only when `GoogleClientID` (and its reversed URL scheme) is
  set in `Info.plist`.
- New tracks default to **iCloud**: it follows the person to a new phone. Apple Photos used to be a storage too, but
  its references are per-device, so a new phone can't find the clips. It is no longer offered. Tracks still in it
  work, and offer to move to iCloud: the phone copies every clip there itself, and only then does the track change over.

Taking a clip writes the full-resolution JPEG to an on-disk outbox first. Storing it in the track's
storage and recording it on the server are then retried until each succeeds, so a dead network, a
signed-out iCloud or an expired Drive token never loses a picture. The camera closes as soon as the clip is in
the outbox; the upload goes on by itself, for as long as iOS lets it once someone leaves the app. Such a clip shows
like any other, and the home screen says "Uploading" or "N clips waiting to upload".

`cd ios/AndEncoreKit && swift test` runs the shared logic's tests on macOS or Linux. The UI tests walk through the
first run and the main screens in the simulator, against `AndEncoreUITests/fake-server.py`. CI does so in light on an
iPhone 17 Pro and in dark on an iPhone SE, and keeps the pictures as the `screens` artifact. CI also compiles the app
(Debug and Release, simulator, unsigned) on macOS for every change under `ios/`.

## Status, honestly

- **Backend**: 87 tests pass against Postgres, clippy clean. CI also builds the Docker image (checked: runs
  as non-root, refuses an unsafe production config) and runs `cargo audit`. Live on Railway since 28 December
  2026, but **no clip has been stored in its bucket yet**.
- **APNs sending is untested against Apple**: the client (HTTP/2, ES256 provider token, dead-token cleanup)
  compiles and is faked in tests, but no real push has been sent. Expect to debug it once with a real key and device.
- **MCP**: checked end to end on a local server with the official Python MCP client: track list, pictures,
  export, a simulated phone approving and sending copies, then a real aligned MP4. The tests cover the old
  `initialize` handshake and the stateless 2026-07-28 requests.
- **Connecting an agent**: Claude Code 2.1.335 signed in to the live server through the real Sign in with Apple page
  and listed tracks. Against a local server it also renewed an expired token on its own, and was disconnected from
  the app in the simulator. The live server accepts ChatGPT's and Gemini's way of identifying themselves, up to Apple's page, but
  **nobody has connected claude.ai, ChatGPT or Gemini yet**. An agent without a shell can look at pictures but can't
  build the video itself. The app and the website show the same prompt to paste; a test in AndEncoreKit compares them.
- **AndEncoreKit**: 46 tests pass on Linux (Swift 6.4).
- **iOS app target**: run once in the simulator against a local server: new track, library import, upload,
  playback, video, connecting an agent, and iCloud signed out (the clip waits). On TestFlight since 28 December
  2026, where an iPhone 17 Pro signs in and takes clips. Saving to iCloud, Drive and push aren't confirmed on a
  real iPhone yet.
- **Locked camera**: its screen and the way of a clip into its track are tested in the simulator, but the simulator
  can't open it from a locked phone. That part **has not been tried on an iPhone yet**.
- **Laravel Rust is a 0.x beta released Dec 1, 2026.** It's pinned to `=0.2.0` because 0.2.0 already
  broke 0.1.x APIs. Budget for upgrade churn.
- Sharing limits: no ownership transfer (if the owner deletes their account, the shared track and everyone's clips
  go with it); moving a track to & encore Cloud, or sending an agent the clips it asked for, runs in the foreground only; clips whose originals live only on
  another device can't be uploaded from this one.
- Not built yet: manual alignment nudging UI, background inbox draining, Android.

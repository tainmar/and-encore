# & encore

Film one to two seconds of your day, as often as you like. The clips play one after the other, as one film. Several
tracks (you, a kid, the dog), each with its own reminder and storage. People can connect an AI agent, which looks at
their clips, takes them out as a zip to edit a video, or cuts long videos into clips and adds them (MCP).

Modelled on [& again](https://github.com/tainmar/and-again), which does the same with photos.

```
backend/   Laravel Rust (0.2.0, beta) API, deployable to Railway
ios/       SwiftUI app (iOS 17+), project generated with XcodeGen
  AndEncoreKit/   platform-free logic: models, API client, reminders, where to cut, the film's timeline
```

## How it fits together

| Concern | How | Why |
|---|---|---|
| A clip | 1 to 2 seconds (100 ms of slack), MP4 or MOV, H.264 or HEVC, 30 MB at most. The server reads the file itself and refuses the rest | The rule is what makes the film work, so nobody can get around it, agents included |
| Filming | One tap. The camera stops by itself after 1, 1.5 or 2 seconds, set per track | Nothing to hold and nothing to cut |
| Strip | Each clip can come with a small JPEG: its beginning, middle and end side by side | The phone and agents can look at many clips without downloading video |
| Old videos | The app takes Live Photos and videos from the library. The middle of a Live Photo becomes a clip by itself, on its own date; on a longer video the person drags to the moments they want | Most people already have years of Live Photos, so the first film doesn't take a year |
| Storage | Per track: **iCloud** (the person's private CloudKit database, the default), **& encore Cloud** (S3-compatible bucket), or **Google Drive** (`drive.file`, hidden until it is configured) | Only & encore Cloud keeps clips on our servers |
| Copies in Apple Photos | Optional, per track and per phone: what the camera films is also added to an album | An extra. The app never reads it back |
| Playback | Every clip or one per day; as filmed or one second each; with sound or without | |
| Video | Made on the phone and shared from there: shape, dates, sound | Nothing is uploaded, and it costs the server nothing |
| Never losing a clip | A clip is written to an outbox on the phone first, then stored and recorded, each retried until it works | A dead network, a full iCloud or an expired Drive token only delays it |
| Accounts | Sign in with Apple, and the server issues a device token | No passwords. `DELETE /api/v1/me` erases everything |
| Reminders | Local notifications, planned on the phone. Random between 9:00 and 20:00 unless changed; today's is cancelled once that day has a clip | No push server needed |
| Locked camera | On iOS 18 and later, a button for the Lock Screen, Control Center and the Action button films **without unlocking** (`ios/LockedCamera`). The app fetches those clips the next time it opens | iOS runs it apart from the app, without network |
| Shared tracks | Invite link. The owner and contributors add clips; contributors delete only their own. **& encore Cloud only** | Nobody else can write to the owner's iCloud or Drive |
| Recently Deleted | Restorable for 7 days, then an hourly tick in the web server erases the files and the personal details | No cron service needed |
| Connecting an agent | OAuth 2.1 at `/api/mcp`: the agent opens a browser, the person signs in with Apple and chooses Connect. Two scopes, `clips:read` and `clips:add` | Nobody handles a key. Agents can't delete, change settings or invite |
| Agents adding clips | `add_clips` gives a signed upload link for one track (24 h). `/api/cut-clips.py` cuts long videos with ffmpeg and sends the clips; running it again adds nothing twice | Video is too big for MCP messages |
| Agents taking clips out | `export_clips` gives signed links to zips (about 500 MB each): the clips in order, `clips.json`, and `make-video.py`, which joins them with ffmpeg | The zip is made while it downloads, and works in any editor |
| Exports from iCloud or Drive | The server has no files for these, so the phone asks its owner. **Nothing is sent until they approve.** The copies are erased after 24 h | A connected agent alone can't pull clips off a phone |
| Agents adding to iCloud or Drive | The clips wait in a server inbox until the app has moved them | |
| Look | Bauhaus, like & again: filming is the blue circle, a clip the red square, playing the two yellow triangles | `ios/AndEncore/Design` |

## Backend

```bash
cd backend
cp .env.example .env                 # point DATABASE_URL at Postgres
cargo run -- key:generate
cargo run -- migrate
cargo run                            # http://127.0.0.1:8000
cargo test                           # needs Postgres
python3 -m unittest tests/scripts_test.py      # the two scripts for agents; needs ffmpeg
```

Requires Rust ≥ 1.99. The `laravel` CLI is optional; `cargo run -- <command>` does the same thing.

API summary (all JSON, `Authorization: Bearer …`):

```
POST   /api/v1/auth/apple                         identity_token, name?, device_name → {token, user}
GET    /api/v1/me            DELETE /api/v1/me     DELETE /api/v1/auth/token
GET    /api/v1/tracks        POST /api/v1/tracks   GET|PATCH|DELETE /api/v1/tracks/{id}
GET    /api/v1/tracks/{id}/clips?from&to&changed_since&limit&cursor  → {data, next_cursor}
POST   /api/v1/tracks/{id}/clips                 multipart clip, strip? + filmed_on (+ captured_at, id); same id twice = no-op
GET|PATCH|DELETE /api/v1/tracks/{id}/clips/{clip}     DELETE = soft delete (7-day restore on cloud); ?permanently=true erases the video now
POST   /api/v1/tracks/{id}/restore   POST /api/v1/tracks/{id}/clips/{clip}/restore
GET|DELETE /api/v1/recently-deleted              list with purges_at · erase every video now (rows stay soft-deleted)
DELETE /api/v1/tracks/{id}/clips/{clip}/blob    device confirms it moved an inbox clip
GET    /api/v1/inbox
GET    /api/v1/connections   DELETE /api/v1/connections/{id}      connected agents · disconnect one
PUT|DELETE /api/v1/auth/token/push                apns token (hex), sandbox
PUT    /api/v1/tracks/{id}/clips/{clip}/blob    owner uploads pixels when a track moves to & encore Cloud
GET|POST /api/v1/tracks/{id}/invites  DELETE …/invites/{invite}   owner; {expires_in_days?, max_uses?} → {code, url}
GET    /api/v1/tracks/{id}/members   DELETE …/members/{membership} owner removes / contributor leaves
GET    /api/v1/invites/{code}                     public preview: track name, owner first name, member count
POST   /api/v1/invites/{code}/accept              join (idempotent)
GET    /                                          the website (backend/docs/home.html)
GET    /.well-known/apple-app-site-association    GET /join/{code} (fallback page)
GET    /api/agents.md                             instructions written for agents
GET    /api/cut-clips.py                          the script they run to cut long videos and upload the clips
ANY    /api/mcp                                   MCP server (connected agents only): list_tracks, list_clips, view_clips, export_clips, get_export, create_track, add_clips
POST   /api/v1/tracks/{id}/imports/{connection}?signature=…  signed link from add_clips: multipart clip, strip? + filmed_on (+ captured_at, id, note)
GET    /.well-known/oauth-protected-resource      GET /.well-known/oauth-authorization-server   how an agent finds the sign-in
GET    /oauth/authorize      POST /oauth/apple    GET|POST /oauth/consent     the browser's part: Sign in with Apple, then Connect or Cancel
POST   /api/oauth/token      POST /api/oauth/register             the agent's part
GET    /api/v1/exports       DELETE /api/v1/exports/{id}          app: open requests for the phone's clips · decline, or erase the copies
POST   /api/v1/exports/{id}/approval              app: the owner said yes
PUT    /api/v1/exports/{id}/clips/{clip}        app: one temporary MP4 copy, or an empty body when the original is gone
GET    /api/v1/exports/{id}/zip/{first}/{last}?signature=…  signed link, no token: those clips, clips.json, make-video.py
```

### Deploying to Railway

Nothing is deployed yet.

1. New service from this repo, **root directory `/backend`**. `railway.toml` has the rest: the `Dockerfile`,
   `migrate --force` before each deploy, a health check on `/up`. To keep the build cache between deploys, start the
   `RUN cargo build` line of the `Dockerfile` with these two mounts, with the service's own ID (Railway refuses any other):
   ```
   RUN --mount=type=cache,id=s/<service id>-/usr/local/cargo/registry,target=/usr/local/cargo/registry \
       --mount=type=cache,id=s/<service id>-/app/target,target=/app/target \
   ```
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

`cd ios/AndEncoreKit && swift test` runs the shared logic's tests on macOS or Linux. The UI tests walk through the first
run and the main screens in the simulator, against `AndEncoreUITests/fake-server.py`, which serves drawn clips.

## Status

- **Backend**: tests pass against a local Postgres. Checked once end to end over MCP: an agent made a track, cut two
  videos into six clips, added them, looked at them, took them out as a zip and built the film.
- **AndEncoreKit**: 47 tests pass on Linux.
- **iOS app**: compiles for iPhone and for the simulator. CI walks through it on three simulated iPhones against a fake
  server: first run, filming, playing, making a video, importing a Live Photo and cutting a longer video, the
  locked camera, copies in Apple Photos. The simulator has no
  camera, so the clips it films are drawn.
- **Not deployed**: no server, domain, bucket, App ID or TestFlight build exists yet. CI builds the Docker image.
- **Never tried**: a real camera, iCloud, Drive, push, the locked camera, and an assistant signing in with Apple.
- **Laravel Rust is a 0.x beta**, pinned to `=0.2.0`. Expect work at each upgrade.
- Limits: if the owner of a shared track deletes their account, everyone's clips in it go too. Sending an agent the clips
  it asked for runs only while the app is open. No Android.

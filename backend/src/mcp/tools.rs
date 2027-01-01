use laravel::prelude::*;
use laravel::str::Uuid;
use laravel::time::civil::Date;
use laravel::url;
use rmcp::ErrorData;
use rmcp::handler::server::common::schema_for_type;
use rmcp::model::{CallToolRequestParams, CallToolResult, ContentBlock, Tool, ToolAnnotations};
use rmcp::schemars::{self, JsonSchema};
use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};

use super::{Agent, previews::preview};
use crate::exports::{self, LIFETIME_HOURS, Selection};
use crate::http::handlers::tracks::{self, NewTrack, authorize};
use crate::http::handlers::{clip_imports, export_zips};
use crate::models::{Clip, Export, ExportClip, ExportStatus, Track};
use crate::notifications;
use crate::oauth::{ADD, READ};

const MAX_VIEWED: usize = 6;
/// claude.ai cuts a tool result at about 150,000 characters; base64 adds a third.
const VIEW_BUDGET_BYTES: usize = 96_000;

#[derive(Deserialize, JsonSchema)]
struct NoArguments {}

#[derive(Deserialize, JsonSchema)]
struct ListClips {
    #[schemars(with = "String", description = "A track id from list_tracks.")]
    track_id: Uuid,
    #[schemars(with = "Option<String>", description = "First day, YYYY-MM-DD.")]
    from: Option<Date>,
    #[schemars(with = "Option<String>", description = "Last day, YYYY-MM-DD.")]
    to: Option<Date>,
    #[schemars(description = "How many to return, 1 to 200. Default 50.", range(min = 1, max = 200))]
    limit: Option<u64>,
    #[schemars(description = "next_cursor from the previous page.")]
    cursor: Option<String>,
}

#[derive(Deserialize, JsonSchema)]
struct ViewClips {
    #[schemars(with = "String", description = "A track id from list_tracks.")]
    track_id: Uuid,
    #[schemars(
        with = "Vec<String>",
        description = "1 to 6 clip ids from list_clips.",
        length(min = 1, max = 6)
    )]
    clip_ids: Vec<Uuid>,
}

#[derive(Deserialize, JsonSchema)]
struct ExportClips {
    #[schemars(with = "String", description = "A track id from list_tracks.")]
    track_id: Uuid,
    #[schemars(
        with = "Option<String>",
        description = "First day, YYYY-MM-DD. Default: the beginning."
    )]
    from: Option<Date>,
    #[schemars(with = "Option<String>", description = "Last day, YYYY-MM-DD. Default: today.")]
    to: Option<Date>,
    #[serde(default)]
    #[schemars(description = "every_clip (default), or one_per_day for each day's first clip.")]
    selection: Selection,
}

#[derive(Deserialize, JsonSchema)]
struct GetExport {
    #[schemars(with = "String", description = "The export_id returned by export_clips.")]
    export_id: Uuid,
}

#[derive(Deserialize, JsonSchema)]
struct CreateTrack {
    #[schemars(
        description = "Whom or what it films, for example Rex, or Lisbon 2027.",
        length(min = 1, max = 100)
    )]
    name: String,
}

#[derive(Deserialize, JsonSchema)]
struct AddClips {
    #[schemars(with = "String", description = "A track id from list_tracks or create_track.")]
    track_id: Uuid,
}

pub fn all() -> Vec<Tool> {
    vec![
        tool::<NoArguments>(
            "list_tracks",
            "List tracks",
            "List the person's tracks: name, number of clips, total length, first and last day, and whether the clips can be opened at once or first need approval on their phone.",
            true,
        ),
        tool::<ListClips>(
            "list_clips",
            "List clips",
            "List a track's clips in order, without the video: id, day, time, length, size, note, and whether it can be viewed now.",
            true,
        ),
        tool::<ViewClips>(
            "view_clips",
            "View clips",
            "Look at up to 6 clips. Each comes as one picture with its beginning, middle and end side by side. For the video files, use export_clips.",
            true,
        ),
        tool::<ExportClips>(
            "export_clips",
            "Export clips",
            "Prepare a track's video files for download, to cut a film or process them elsewhere. If they live on the person's phone or in their own cloud, this sends a request they must approve in the & encore app. The export is erased after 24 hours. Follow with get_export.",
            false,
        ),
        tool::<GetExport>(
            "get_export",
            "Check an export",
            "Check an export. Once ready, returns links to zip files holding the clips in order, a list with their dates, lengths and notes, and a script that joins them into one MP4.",
            true,
        ),
        tool::<CreateTrack>(
            "create_track",
            "Create a track",
            "Create a track, for a subject that list_tracks doesn't have yet.",
            false,
        ),
        tool::<AddClips>(
            "add_clips",
            "Add clips",
            "Get a link to send 1 to 2 second clips to, and a script that cuts them out of longer videos. Needs a shell that can read the files. If the track is shared by someone else, check with the person first.",
            false,
        ),
    ]
}

fn tool<T: JsonSchema + 'static>(
    name: &'static str,
    title: &'static str,
    description: &'static str,
    read_only: bool,
) -> Tool {
    Tool::new(name, description, schema_for_type::<T>())
        .with_title(title)
        .with_annotations(
            ToolAnnotations::new()
                .read_only(read_only)
                .destructive(false)
                .open_world(false),
        )
}

pub async fn call(agent: &Agent, request: CallToolRequestParams) -> Result<CallToolResult, ErrorData> {
    let arguments = Value::Object(request.arguments.unwrap_or_default());
    let needed = match request.name.as_ref() {
        "create_track" | "add_clips" => ADD,
        _ => READ,
    };
    if !agent.scope.split(' ').any(|scope| scope == needed) {
        return Ok(CallToolResult::error(vec![ContentBlock::text(format!(
            "The person didn't allow this ({needed}). They can disconnect and connect again to allow it."
        ))]));
    }
    let result = match request.name.as_ref() {
        "list_tracks" => list_tracks(agent).await,
        "list_clips" => list_clips(agent, parse(arguments)?).await,
        "view_clips" => view_clips(agent, parse(arguments)?).await,
        "export_clips" => export_clips(agent, parse(arguments)?).await,
        "get_export" => get_export(agent, parse(arguments)?).await,
        "create_track" => create_track(agent, parse(arguments)?).await,
        "add_clips" => add_clips(agent, parse(arguments)?).await,
        name => return Err(ErrorData::invalid_params(format!("Unknown tool: {name}"), None)),
    };

    // The agent can act on "no clips in that period", not on a database error...
    result.or_else(|error| {
        let message = match error.status().as_u16() {
            404 => "Not found. Use list_tracks and list_clips for valid ids.".to_owned(),
            400..=499 => error.to_string(),
            _ => {
                tracing::error!(%error, tool = %request.name, "MCP tool failed");
                "& encore had a problem. Try again in a minute.".to_owned()
            }
        };
        Ok(CallToolResult::error(vec![ContentBlock::text(message)]))
    })
}

fn parse<T: DeserializeOwned>(arguments: Value) -> Result<T, ErrorData> {
    serde_json::from_value(arguments).map_err(|error| ErrorData::invalid_params(error.to_string(), None))
}

fn reply(value: Value) -> laravel::Result<CallToolResult> {
    Ok(CallToolResult::success(vec![ContentBlock::text(value.to_string())]))
}

async fn list_tracks(agent: &Agent) -> laravel::Result<CallToolResult> {
    let mut tracks = Track::visible_to(&agent.user).await?;
    tracks.load_count(Track::live_clips).await?;
    tracks.load_sum(Track::live_clips, Clip::duration_ms).await?;
    tracks.load_min(Track::live_clips, Clip::filmed_on).await?;
    tracks.load_max(Track::live_clips, Clip::filmed_on).await?;

    let tracks: Vec<Value> = tracks
        .into_iter()
        .map(|track| {
            json!({
                "track_id": track.id,
                "name": track.name,
                "shared_by_someone_else": track.user_id != agent.user.id,
                "clips": track.live_clips.count(),
                "seconds": track.live_clips.sum(Clip::duration_ms) as f64 / 1000.0,
                "first_day": track.live_clips.min(Clip::filmed_on),
                "last_day": track.live_clips.max(Clip::filmed_on),
                "files": if track.storage.is_on_server() {
                    "available now"
                } else {
                    "on the person's phone or in their own cloud: exporting needs their approval in the & encore app"
                },
            })
        })
        .collect();
    reply(json!({ "tracks": tracks }))
}

async fn list_clips(agent: &Agent, input: ListClips) -> laravel::Result<CallToolResult> {
    let track = visible_track(agent, input.track_id).await?;
    let page = track
        .playback(input.from, input.to)
        .cursor_paginate(input.limit.unwrap_or(50).clamp(1, 200))
        .cursor(input.cursor)
        .await?;
    let next_cursor = page.next_cursor();
    let clips = page.into_items();
    let copies = exported_copies(agent, &clips).await?;

    let clips: Vec<Value> = clips
        .into_iter()
        .map(|clip| {
            json!({
                "clip_id": clip.id,
                "filmed_on": clip.filmed_on,
                "captured_at": clip.captured_at,
                "note": clip.note,
                "duration_ms": clip.duration_ms,
                "width": clip.width,
                "height": clip.height,
                "viewable_now": clip.strip_path.is_some()
                    || copies.iter().any(|copy| copy.clip_id == clip.id && copy.strip_path.is_some()),
            })
        })
        .collect();
    reply(json!({ "clips": clips, "next_cursor": next_cursor }))
}

async fn view_clips(agent: &Agent, input: ViewClips) -> laravel::Result<CallToolResult> {
    if input.clip_ids.is_empty() || input.clip_ids.len() > MAX_VIEWED {
        laravel::abort!(422, "Ask for 1 to {MAX_VIEWED} clips at a time.");
    }
    let track = visible_track(agent, input.track_id).await?;
    let clips = track
        .playback(None, None)
        .filter(Clip::id.is_in(&input.clip_ids))
        .get()
        .await?;
    if clips.is_empty() {
        laravel::abort!(404);
    }

    let copies = exported_copies(agent, &clips).await?;
    let budget = VIEW_BUDGET_BYTES / clips.len();
    let mut content = Vec::new();
    for clip in clips {
        let copy = copies.iter().find(|copy| copy.clip_id == clip.id);
        let label = format!(
            "{} ({:.1} s, clip {})",
            clip.filmed_on,
            f64::from(clip.duration_ms) / 1000.0,
            clip.id
        );
        let has_file = clip.blob_path.is_some() || copy.is_some();
        let Some(path) = clip.strip_path.or(copy.and_then(|copy| copy.strip_path.clone())) else {
            content.push(ContentBlock::text(if has_file {
                format!("{label}: it was added without pictures of it. export_clips gives the video file.")
            } else {
                format!(
                    "{label}: this clip is not on & encore's servers. Use export_clips so the person can approve sending it."
                )
            }));
            continue;
        };
        match preview(&path, budget).await? {
            Some(jpeg) => {
                content.push(ContentBlock::text(format!("{label}: beginning, middle, end")));
                content.push(ContentBlock::image(jpeg, "image/jpeg"));
            }
            None => content.push(ContentBlock::text(format!(
                "{label}: can't be shown here. export_clips gives the video file."
            ))),
        }
    }
    Ok(CallToolResult::success(content))
}

async fn export_clips(agent: &Agent, input: ExportClips) -> laravel::Result<CallToolResult> {
    let track = visible_track(agent, input.track_id).await?;
    let export = exports::create(
        &agent.user,
        &track,
        &agent.connection,
        input.from,
        input.to,
        input.selection,
    )
    .await?;
    if export.approved_at.is_none() {
        let clips = exports::progress(&export).await?.total;
        notifications::export_requested(&agent.user, &track, &agent.connection, clips).await?;
    }
    describe(export, &track).await
}

async fn get_export(agent: &Agent, input: GetExport) -> laravel::Result<CallToolResult> {
    let export = Export::find_or_fail(input.export_id).await?;
    laravel::abort_if(export.access_token_id != agent.connection.id, 404)?;
    let track = visible_track(agent, export.track_id).await?;
    describe(export, &track).await
}

async fn create_track(agent: &Agent, input: CreateTrack) -> laravel::Result<CallToolResult> {
    let name = input.name.trim();
    if name.is_empty() || name.chars().count() > 100 {
        laravel::abort!(422, "The name must have 1 to 100 characters.");
    }
    let new: NewTrack = serde_json::from_value(json!({ "name": name }))?;
    let track = tracks::add(&agent.user, new).await?;
    reply(json!({ "track_id": track.id, "name": track.name }))
}

async fn add_clips(agent: &Agent, input: AddClips) -> laravel::Result<CallToolResult> {
    let track = visible_track(agent, input.track_id).await?;
    let url = url::temporary_signed_route(
        clip_imports::store,
        LIFETIME_HOURS.hours(),
        (track.id, agent.connection.id),
    )?;
    reply(json!({
        "track": track.name,
        "upload_url": url,
        "expires_in_hours": LIFETIME_HOURS,
        "cut_clips_script": url::to("/api/cut-clips.py"),
        "next_step": "A clip lasts 1 to 2 seconds. Easiest: curl -fsSO CUT_CLIPS_SCRIPT, then python3 cut-clips.py VIDEO... --at 12.5 --length 1.5 --upload 'UPLOAD_URL'. It needs ffmpeg, cuts, encodes, makes the strip, reads the date in the file and sends the result; --every 60 takes a moment every minute instead, and without --upload it only writes files, so you can look at them first. See --help. To send a clip that is already cut, one per request: curl -fsS -H 'Accept: application/json' -F clip=@clip.mp4 -F strip=@strip.jpg -F filmed_on=2016-05-01 -F captured_at=2016-05-01T08:14:00Z -F id=UUID 'UPLOAD_URL'. MP4 or MOV, H.264 or HEVC (hvc1), 30 MB at most, encoded again after cutting. filmed_on is required: the calendar day it was filmed, in local time, and not the file's date. captured_at is the exact moment and keeps a day's clips in order. strip is one JPEG with the clip's beginning, middle and end side by side, without which view_clips can't show it. id is a UUID you derive from the file and the moment (a UUIDv5), so that sending it again never makes a duplicate. At most 2 requests at a time. On 429, wait for Retry-After. The link works for anyone, so share it with nobody; when it expires, call add_clips again. Afterwards, tell the person to open the & encore app once, so that it can put the clips in their storage. If you can't run commands, tell the person to do this from an agent on their computer, such as Claude Code.",
    }))
}

async fn describe(export: Export, track: &Track) -> laravel::Result<CallToolResult> {
    let progress = exports::progress(&export).await?;
    let status = exports::status(&export, &progress);
    let mut answer = json!({
        "export_id": export.id,
        "track": track.name,
        "status": status,
        "clips": progress.total,
        "clips_ready": progress.ready,
        "expires_at": export.expires_at,
    });
    if progress.missing > 0 {
        answer["clips_not_found_on_phone"] = json!(progress.missing);
    }

    answer["next_step"] = match status {
        ExportStatus::WaitingForApproval => json!(
            "Tell the person to open the & encore app on their phone and approve the request. Then call get_export again when they say it is done; don't poll."
        ),
        ExportStatus::Copying => json!(
            "The phone is sending the clips. Ask the person to keep the & encore app open, then call get_export again in a minute."
        ),
        ExportStatus::Declined => json!("The person declined. Don't ask again unless they tell you to."),
        ExportStatus::Expired => json!("This export was erased. Call export_clips again if it is still needed."),
        ExportStatus::Ready if progress.ready == 0 => {
            json!("The phone could not find any of these clips. Tell the person.")
        }
        ExportStatus::Ready => {
            let mut zips = Vec::new();
            for part in exports::zips(&exports::available(&export).await?) {
                let range = (export.id, part[0].position, part[part.len() - 1].position);
                zips.push(json!({
                    "url": url::temporary_signed_route(export_zips::show, LIFETIME_HOURS.hours(), range)?,
                    "clips": part.len(),
                    "megabytes": part.iter().map(|clip| clip.byte_size).sum::<i64>() / 1_000_000 + 1,
                }));
            }
            answer["zips"] = json!(zips);
            json!(
                "Download every zip and unpack them all into one folder. For each: curl -fsSo part.zip 'URL' && python3 -m zipfile -e part.zip and-encore. clips.json lists the video files in order with their dates, for whatever you want to do with them. To join them into one film: python3 and-encore/make-video.py -o film.mp4 (needs ffmpeg; see --help for rhythm, size, dates and music). The links work for anyone, so share them with nobody but the person. If you can't run commands, give the person the links, or tell them the & encore app saves the same film from the track's player."
            )
        }
    };
    reply(answer)
}

async fn visible_track(agent: &Agent, id: Uuid) -> laravel::Result<Track> {
    let track = Track::find_or_fail(id).await?;
    authorize(&agent.user, &track).await?;
    Ok(track)
}

/// Copies this agent was already given in an export that is still open.
async fn exported_copies(agent: &Agent, clips: &[Clip]) -> laravel::Result<Vec<ExportClip>> {
    let ids: Vec<Uuid> = clips.iter().map(|clip| clip.id).collect();
    ExportClip::query()
        .filter(ExportClip::clip_id.is_in(&ids) & ExportClip::path.is_not_null())
        .has_where(
            ExportClip::export,
            Export::access_token_id.eq(agent.connection.id) & Export::open(),
        )
        .get()
        .await
}

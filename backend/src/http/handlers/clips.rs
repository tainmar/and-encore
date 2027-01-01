use laravel::db;
use laravel::http::{Created, NoContent, UploadedFile};
use laravel::model::{create, update};
use laravel::prelude::*;
use laravel::storage;
use laravel::str::Uuid;
use laravel::time::{Timestamp, civil::Date};
use laravel::validation::Sometimes;
use serde::Serialize;

use crate::http::handlers::tracks::{Deletion, authorize};
use crate::models::{Clip, Role, Source, Track, User};
use crate::notifications;
use crate::trash;
use crate::video::{self, Video};

#[laravel::query]
pub struct ClipFilters {
    pub from: Option<Date>,
    pub to: Option<Date>,
    /// Incremental sync: only clips changed at or after this instant...
    pub changed_since: Option<Timestamp>,
    #[default = 200]
    #[validate(between(1, 500))]
    pub limit: u64,
}

/// Multipart for uploads; the iOS app may also send JSON without `clip` to record one whose video is
/// in the user's own storage (iCloud, Drive), and then says itself how long and how big it is...
#[laravel::input]
#[validate(authenticated)]
pub struct NewClip {
    // Its format is checked by reading it (`video::read`)...
    #[validate(max_kilobytes(30720))]
    pub clip: Option<UploadedFile>,
    /// Its beginning, middle and end side by side, for agents: they look at pictures, not at video...
    #[validate(mimes("jpg"), max_kilobytes(1024))]
    pub strip: Option<UploadedFile>,
    #[validate(between(1000, 2100))]
    pub duration_ms: Option<i32>,
    #[validate(between(1, 8192))]
    pub width: Option<i32>,
    #[validate(between(1, 8192))]
    pub height: Option<i32>,
    #[validate(required, date)]
    pub filmed_on: Date,
    pub captured_at: Option<Timestamp>,
    pub id: Option<Uuid>,
    pub source: Option<Source>,
    #[validate(max_length(255))]
    pub device_ref: Option<String>,
    #[validate(max_length(500))]
    pub note: Option<String>,
}

#[laravel::input(fills = Clip)]
#[validate(authenticated)]
pub struct EditClip {
    #[validate(max_length(255))]
    pub device_ref: Sometimes<Option<String>>,
    #[validate(max_length(500))]
    pub note: Sometimes<Option<String>>,
}

#[derive(Serialize)]
pub struct ClipResource {
    #[serde(flatten)]
    pub clip: Clip,
    pub has_blob: bool,
    /// Short-lived signed URL; present only while this server holds the clip...
    pub download_url: Option<String>,
    /// The same for the picture that stands for it...
    pub strip_url: Option<String>,
}

#[derive(Serialize)]
pub struct ClipPage {
    pub data: Vec<ClipResource>,
    /// Opaque; pass back as `cursor` for the next page. Null on the last page...
    pub next_cursor: Option<String>,
}

#[derive(Debug, thiserror::Error, laravel::errors::Status)]
#[error("This clip ID is already used by another track.")]
#[status(409)]
pub struct ClipIdTaken;

pub async fn index(
    Authenticated(user): Authenticated<User>,
    track: Track,
    Query(filters): Query<ClipFilters>,
) -> laravel::Result<Json<ClipPage>> {
    authorize(&user, &track).await?;

    let mut query = track.playback(filters.from, filters.to);
    if let Some(since) = filters.changed_since {
        query = query.filter(Clip::updated_at.ge(since));
    }

    let page = query.cursor_paginate(filters.limit).await?;
    let next_cursor = page.next_cursor();
    let mut data = Vec::new();
    for clip in page.into_items() {
        data.push(resource(clip).await?);
    }

    Ok(Json(ClipPage { data, next_cursor }))
}

pub async fn store(
    Authenticated(user): Authenticated<User>,
    track: Track,
    Valid(input): Valid<NewClip>,
) -> laravel::Result<Created<ClipResource>> {
    Ok(Created(resource(add(&user, &track, input, false).await?).await?))
}

/// Everyone's clips come in here: the app's, and the ones an agent imports.
pub async fn add(user: &User, track: &Track, input: NewClip, from_agent: bool) -> laravel::Result<Clip> {
    authorize(user, track).await?;

    // Retries after a dropped connection resend the same client ID: answer with what's stored...
    if let Some(id) = input.id
        && let Some(existing) = Clip::find(id).await?
    {
        return already_stored(existing, track);
    }
    if input.clip.is_none() && (from_agent || track.storage.is_on_server()) {
        laravel::abort!(422, "The clip field is required for this track.");
    }
    if input.filmed_on > laravel::time::today().plus(1.days()) {
        laravel::abort!(422, "The taken on date can't be in the future.");
    }

    let id = input.id.unwrap_or_else(laravel::str::uuid7);
    // An agent has no device storage, and a device_ref would hide its upload from the inbox...
    let device_ref = if from_agent { None } else { input.device_ref.clone() };
    let source = match (from_agent, input.source) {
        (true, _) => Source::Api,
        (false, Some(Source::Api)) | (false, None) => Source::Camera,
        (false, Some(source)) => source,
    };

    let (stored, video) = match &input.clip {
        Some(file) => {
            let video = video::read(file.path()).await?;
            (
                Some(keep(&track.blob_directory(), id, file, input.strip.as_ref(), &video).await?),
                video,
            )
        }
        None => (None, described(&input)?),
    };

    let inserted = create!(Clip {
        id,
        track,
        filmed_on: input.filmed_on,
        captured_at: input.captured_at.unwrap_or_else(|| laravel::now().timestamp()),
        source,
        uploaded_by: user.id,
        duration_ms: video.duration_ms,
        width: video.width,
        height: video.height,
        blob_path: stored.as_ref().map(|stored| stored.blob_path.clone()),
        strip_path: stored.as_ref().and_then(|stored| stored.strip_path.clone()),
        content_type: stored.as_ref().map(|_| video.content_type().to_owned()),
        byte_size: stored.as_ref().map(|stored| stored.byte_size),
        device_ref,
        note: input.note,
    })
    .await;
    let clip = match inserted {
        Ok(clip) => clip,
        // Two retries raced past the lookup above; the loser answers like a retry would...
        Err(error) if db::is_unique_violation(&error) => {
            let existing = Clip::find_or_fail(id).await?;
            // Both wrote to the same place, unless one sent another format...
            if let Some(stored) = &stored
                && existing.blob_path.as_ref() != Some(&stored.blob_path)
            {
                discard(&stored.blob_path).await;
            }
            return already_stored(existing, track);
        }
        Err(error) => {
            for path in stored.iter().flat_map(Stored::paths) {
                discard(path).await;
            }
            return Err(error);
        }
    };

    if let Some(stored) = &stored {
        ensure_not_erased(id, stored).await?;
    }

    // The clip is saved; a push failure must not turn the upload into an error...
    if let Err(error) = notifications::clip_added(track, &clip, user).await {
        laravel::report(error);
    }

    Ok(clip)
}

pub async fn show(
    Authenticated(user): Authenticated<User>,
    track: Track,
    clip: Clip,
) -> laravel::Result<Json<ClipResource>> {
    authorize(&user, &track).await?;
    ensure_live(&clip)?;

    Ok(Json(resource(clip).await?))
}

pub async fn update(
    Authenticated(user): Authenticated<User>,
    track: Track,
    mut clip: Clip,
    Valid(input): Valid<EditClip>,
) -> laravel::Result<Json<ClipResource>> {
    let role = authorize(&user, &track).await?;
    ensure_live(&clip)?;
    // Same rule as deleting: a contributor edits only their own clips...
    laravel::abort_unless(role == Role::Owner || clip.uploaded_by == Some(user.id), 403)?;

    update!(clip { ..input }).await?;

    Ok(Json(resource(clip).await?))
}

/// A soft delete either way. On & encore Cloud tracks the files wait 7 days in Recently Deleted;
/// elsewhere the app also deletes the original from iCloud or Drive, so it can't come back.
pub async fn destroy(
    Authenticated(user): Authenticated<User>,
    track: Track,
    mut clip: Clip,
    Query(deletion): Query<Deletion>,
) -> laravel::Result<NoContent> {
    let role = authorize(&user, &track).await?;
    // Contributors may take back their own clips; only the owner curates everyone's...
    laravel::abort_unless(role == Role::Owner || clip.uploaded_by == Some(user.id), 403)?;

    if deletion.permanently || !track.storage.is_on_server() {
        trash::purge_clip(clip).await?;
    } else {
        trash::trash_clip(&mut clip).await?;
    }
    Ok(NoContent)
}

/// The same client ID sent twice is a no-op; reusing it on another track is a client bug.
fn already_stored(existing: Clip, track: &Track) -> laravel::Result<Clip> {
    if existing.track_id != track.id {
        return Err(ClipIdTaken.into());
    }
    Ok(existing)
}

/// What went into storage for one clip.
pub struct Stored {
    pub blob_path: String,
    pub strip_path: Option<String>,
    pub byte_size: i64,
}

impl Stored {
    pub fn paths(&self) -> impl Iterator<Item = &str> {
        [Some(self.blob_path.as_str()), self.strip_path.as_deref()]
            .into_iter()
            .flatten()
    }
}

/// Named after the clip, so sending it again overwrites it.
pub async fn keep(
    directory: &str,
    id: Uuid,
    clip: &UploadedFile,
    strip: Option<&UploadedFile>,
    video: &Video,
) -> laravel::Result<Stored> {
    let blob_path = clip.store_as(directory, format!("{id}.{}", video.extension())).await?;
    let strip_path = match strip {
        Some(strip) => match strip.store_as(directory, format!("{id}.strip.jpg")).await {
            Ok(path) => Some(path),
            Err(error) => {
                discard(&blob_path).await;
                return Err(error);
            }
        },
        None => None,
    };
    Ok(Stored {
        blob_path,
        strip_path,
        byte_size: clip.size() as i64,
    })
}

/// A clip that stays in its owner's storage: the app says how long and how big it is.
fn described(input: &NewClip) -> laravel::Result<Video> {
    let (Some(duration_ms), Some(width), Some(height)) = (input.duration_ms, input.width, input.height) else {
        laravel::abort!(
            422,
            "Without the clip itself, duration_ms, width and height are required."
        );
    };
    Ok(Video {
        duration_ms,
        width,
        height,
        is_quicktime: false,
    })
}

/// A file stored for a row that never got written would be an orphan nobody can see or erase.
async fn discard(path: &str) {
    if let Err(error) = storage::delete(path).await {
        laravel::report(error);
    }
}

/// An upload can take minutes, and its clip, track or account may be erased meanwhile. Erasing marks
/// the row first and deletes files after, so checking once the row has its file leaves no gap.
pub async fn ensure_not_erased(id: Uuid, stored: &Stored) -> laravel::Result<()> {
    let clip = Clip::query().filter(Clip::id.eq(id)).with(Clip::track).first().await?;
    match clip {
        Some(clip) if clip.deleted_at.is_none() && clip.track.deleted_at.is_none() => return Ok(()),
        Some(clip) => trash::purge_clip(clip).await?,
        None => {
            for path in stored.paths() {
                storage::delete(path).await?;
            }
        }
    }
    laravel::abort!(404)
}

/// Clips in Recently Deleted answer 404 everywhere but restore and erase.
pub fn ensure_live(clip: &Clip) -> laravel::Result<()> {
    laravel::abort_if(clip.deleted_at.is_some(), 404)
}

pub async fn resource(clip: Clip) -> laravel::Result<ClipResource> {
    Ok(ClipResource {
        has_blob: clip.blob_path.is_some(),
        download_url: link(clip.blob_path.as_deref()).await?,
        strip_url: link(clip.strip_path.as_deref()).await?,
        clip,
    })
}

async fn link(path: Option<&str>) -> laravel::Result<Option<String>> {
    Ok(match path {
        Some(path) => Some(storage::temporary_url(path, 30.minutes()).await?),
        None => None,
    })
}

pub async fn delete_files(clip: &Clip) -> laravel::Result<()> {
    for path in [&clip.blob_path, &clip.strip_path].into_iter().flatten() {
        storage::delete(path).await?;
    }
    Ok(())
}

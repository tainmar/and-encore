//! Exports: how an agent gets clips out, to cut them into a film or to work through the whole stock.
//!
//! & encore Cloud tracks are ready at once. For iCloud and Drive tracks the server has no clips: the
//! phone asks its owner, then sends playback-size copies that are erased 24 hours later. Nothing leaves the phone without that approval.

use laravel::db::{self, Condition};
use laravel::model::{create, row, update};
use laravel::prelude::*;
use laravel::storage;
use laravel::str::Uuid;
use laravel::time::{Timestamp, civil::Date};
use rmcp::schemars::{self, JsonSchema};
use serde::Deserialize;

use crate::models::{AccessToken, Clip, Export, ExportClip, ExportStatus, Track, User};

pub const LIFETIME_HOURS: i64 = 24;
pub const MAX_CLIPS: usize = 5000;
const MAX_OPEN_EXPORTS: u64 = 20;
/// Railway cuts a request after 15 minutes: this much gets through at 5 Mbit/s.
const MAX_ZIP_BYTES: i64 = 500_000_000;

// Not a doc comment: this is also an MCP argument, and agents would read it as its description...
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Selection {
    #[default]
    EveryClip,
    OnePerDay,
}

/// Of the clips still on the track: how many can be downloaded, how many the phone has yet to
/// send, and how many it could not find.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, db::FromRow)]
pub struct Progress {
    pub total: i64,
    pub ready: i64,
    pub waiting: i64,
    pub missing: i64,
}

pub async fn create(
    user: &User,
    track: &Track,
    agent: &AccessToken,
    from: Option<Date>,
    to: Option<Date>,
    selection: Selection,
) -> laravel::Result<Export> {
    let open = Export::query()
        .filter(Export::access_token_id.eq(agent.id) & Export::open())
        .count()
        .await?;
    if open >= MAX_OPEN_EXPORTS {
        laravel::abort!(
            429,
            "There are already {MAX_OPEN_EXPORTS} exports. Use one of those, or wait until they expire."
        );
    }

    let clips = select(track.playback(from, to).get().await?, selection);
    if clips.is_empty() {
        laravel::abort!(422, "This track has no clips in that period.");
    }
    if clips.len() > MAX_CLIPS {
        laravel::abort!(
            422,
            "That is {} clips; an export holds up to {MAX_CLIPS}. Ask for a shorter period or one clip per day.",
            clips.len()
        );
    }

    let now = laravel::now().timestamp();
    db::transaction(async |_| {
        // A new request replaces the one still waiting on the phone, so nobody faces a pile of them...
        Export::query()
            .filter(
                Export::access_token_id.eq(agent.id)
                    & Export::track_id.eq(track.id)
                    & Export::approved_at.is_null()
                    & Export::declined_at.is_null(),
            )
            .delete()
            .await?;
        let export = create!(Export {
            id: laravel::str::uuid7(),
            track,
            user,
            access_token: agent,
            approved_at: track.storage.is_on_server().then_some(now),
            expires_at: now.plus(LIFETIME_HOURS.hours()),
        })
        .await?;
        ExportClip::insert(clips.iter().map(|clip_id| {
            row!(ExportClip {
                export_id: export.id,
                clip_id: *clip_id
            })
        }))
        .await?;
        Ok(export)
    })
    .await
}

/// The same choice as the app's player: every clip in order, or each day's first.
fn select(clips: Vec<Clip>, selection: Selection) -> Vec<Uuid> {
    match selection {
        Selection::EveryClip => clips.iter().map(|clip| clip.id).collect(),
        Selection::OnePerDay => clips
            .chunk_by(|a, b| a.filmed_on == b.filmed_on)
            .map(|day| day[0].id)
            .collect(),
    }
}

pub async fn progress(export: &Export) -> laravel::Result<Progress> {
    let progress = db::query!(
        "SELECT COUNT(*) AS total,
                COUNT(*) FILTER (WHERE file IS NOT NULL) AS ready,
                COUNT(*) FILTER (WHERE file IS NULL AND NOT is_missing) AS waiting,
                COUNT(*) FILTER (WHERE file IS NULL AND is_missing) AS missing
         FROM (
             SELECT COALESCE(clips.blob_path, export_clips.path) AS file, export_clips.is_missing
             FROM export_clips JOIN clips ON clips.id = export_clips.clip_id
             WHERE export_clips.export_id = {export.id} AND clips.deleted_at IS NULL
         ) AS exported"
    )
    .select_one_as()
    .await?;
    Ok(progress.unwrap_or_default())
}

/// A clip that can be downloaded now. Its position counts the whole export, including clips that
/// are missing or were deleted since, so it never changes from one download to the next.
#[derive(db::FromRow)]
pub struct Exported {
    pub position: i64,
    pub path: String,
    pub byte_size: i64,
    pub filmed_on: Date,
    pub captured_at: Timestamp,
    pub duration_ms: i32,
    pub width: i32,
    pub height: i32,
    pub note: Option<String>,
}

/// In playback order, the order `create` stored them in.
pub async fn available(export: &Export) -> laravel::Result<Vec<Exported>> {
    db::query!(
        "SELECT * FROM (
             SELECT ROW_NUMBER() OVER (ORDER BY export_clips.id) AS position,
                    COALESCE(clips.blob_path, export_clips.path) AS path,
                    COALESCE(export_clips.byte_size, clips.byte_size, 0) AS byte_size,
                    clips.filmed_on, clips.captured_at, clips.duration_ms, clips.width, clips.height, clips.note, clips.deleted_at
             FROM export_clips JOIN clips ON clips.id = export_clips.clip_id
             WHERE export_clips.export_id = {export.id}
         ) AS exported
         WHERE path IS NOT NULL AND deleted_at IS NULL
         ORDER BY position"
    )
    .select_as()
    .await
}

/// Splits an export into zips small enough to download in one request.
pub fn zips(clips: &[Exported]) -> Vec<&[Exported]> {
    let mut size = clips.first().map_or(0, |first| first.byte_size);
    clips
        .chunk_by(|_, next| {
            size += next.byte_size;
            let fits = size <= MAX_ZIP_BYTES;
            if !fits {
                size = next.byte_size;
            }
            fits
        })
        .collect()
}

pub fn status(export: &Export, progress: &Progress) -> ExportStatus {
    if export.declined_at.is_some() {
        ExportStatus::Declined
    } else if !export.is_open() {
        ExportStatus::Expired
    } else if export.approved_at.is_none() {
        ExportStatus::WaitingForApproval
    } else if progress.waiting > 0 {
        ExportStatus::Copying
    } else {
        ExportStatus::Ready
    }
}

/// The clips the phone still has to send, in playback order.
pub async fn waiting_clip_ids(export: &Export) -> laravel::Result<Vec<Uuid>> {
    db::query!(
        "SELECT clips.id
         FROM export_clips JOIN clips ON clips.id = export_clips.clip_id
         WHERE export_clips.export_id = {export.id}
           AND export_clips.path IS NULL AND NOT export_clips.is_missing
           AND clips.blob_path IS NULL AND clips.deleted_at IS NULL
         ORDER BY clips.filmed_on, clips.captured_at, clips.id"
    )
    .select_as::<Uuid>()
    .await
}

/// The full 24 hours start at approval, not when the agent asked.
pub async fn approve(export: &mut Export) -> laravel::Result<()> {
    if export.approved_at.is_none() {
        let now = laravel::now().timestamp();
        update!(export {
            approved_at: Some(now),
            expires_at: now.plus(LIFETIME_HOURS.hours()),
        })
        .await?;
    }
    Ok(())
}

pub async fn decline(export: &mut Export) -> laravel::Result<()> {
    update!(export {
        declined_at: Some(laravel::now().timestamp())
    })
    .await?;
    erase(export).await
}

/// Closed first, so a copy still on its way in is refused. Then files before rows: whatever fails
/// here is retried by `purge_expired`.
async fn erase(export: &mut Export) -> laravel::Result<()> {
    if export.is_open() {
        update!(export {
            expires_at: laravel::now().timestamp()
        })
        .await?;
    }
    storage::delete_directory(&export.directory()).await?;
    export.frames().delete().await?;
    update!(export {
        files_purged_at: Some(laravel::now().timestamp())
    })
    .await
}

pub async fn erase_all_of(agent: &AccessToken) -> laravel::Result<()> {
    erase_where(Export::access_token_id.eq(agent.id)).await
}

/// "Erase now" must not leave a copy behind in an export.
pub async fn erase_copies_of_clip(clip: &Clip) -> laravel::Result<()> {
    let copies = ExportClip::query()
        .filter(ExportClip::clip_id.eq(clip.id) & ExportClip::path.is_not_null())
        .get()
        .await?;
    for mut copy in copies {
        for path in [&copy.path, &copy.strip_path].into_iter().flatten() {
            storage::delete(path).await?;
        }
        update!(copy {
            path: None::<String>,
            strip_path: None::<String>
        })
        .await?;
    }
    Ok(())
}

pub async fn erase_copies_of_track(track: &Track) -> laravel::Result<()> {
    erase_where(Export::track_id.eq(track.id)).await
}

async fn erase_where(condition: Condition) -> laravel::Result<()> {
    let exports = Export::query()
        .filter(condition & Export::files_purged_at.is_null())
        .get()
        .await?;
    for mut export in exports {
        erase(&mut export).await?;
    }
    Ok(())
}

/// Runs hourly inside the web server (see `app.rs`).
pub async fn purge_expired() -> laravel::Result<()> {
    let expired = Export::query()
        .filter(Export::expires_at.lt(laravel::now().timestamp()) & Export::files_purged_at.is_null())
        .limit(500)
        .get()
        .await?;
    for mut export in expired {
        let id = export.id;
        if let Err(error) = erase(&mut export).await {
            tracing::error!(%error, export_id = %id, "could not erase an expired export");
        }
    }
    Ok(())
}

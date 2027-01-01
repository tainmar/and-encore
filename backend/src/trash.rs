//! Recently Deleted. Deleting is a soft delete: the track and clip rows stay in the database for
//! good, hidden everywhere. The stored files are erased 7 days later (or at once when the person
//! asks), together with the personal details on the rows: notes, device references and the track's name (often a child's). From then on nothing can be restored.
//!
//! Device-storage clips skip the wait: the app removes the original from iCloud or Drive
//! at the same moment, so there is nothing left to bring back.

use laravel::cache;
use laravel::model::update;
use laravel::prelude::*;
use laravel::storage;
use laravel::time::Timestamp;

use crate::exports;
use crate::http::handlers::clips::delete_files;
use crate::models::{Clip, Track};

pub const RETENTION_DAYS: i64 = 7;

/// What a purged track is called from then on: the row stays, the name it was given does not.
pub const PURGED_TRACK_NAME: &str = "Deleted track";

pub fn purges_at(deleted_at: Timestamp) -> Timestamp {
    deleted_at.plus(RETENTION_DAYS.days())
}

pub async fn trash_track(track: &mut Track) -> laravel::Result<()> {
    if track.deleted_at.is_none() {
        update!(track {
            deleted_at: Some(laravel::now().timestamp())
        })
        .await?;
    }
    Ok(())
}

pub async fn trash_clip(clip: &mut Clip) -> laravel::Result<()> {
    if clip.deleted_at.is_none() {
        update!(clip {
            deleted_at: Some(laravel::now().timestamp())
        })
        .await?;
    }
    Ok(())
}

/// Soft-deletes the track if it isn't already, then erases every file stored for it. Files
/// first, then the marks: a failure leaves the track to retry, never a mark over a live file.
pub async fn purge_track(mut track: Track) -> laravel::Result<()> {
    trash_track(&mut track).await?;
    storage::delete_directory(&track.blob_directory()).await?;
    exports::erase_copies_of_track(&track).await?;

    let now = laravel::now().timestamp();
    track
        .clips()
        .update()
        .blob_path(None::<String>)
        .device_ref(None::<String>)
        .strip_path(None::<String>)
        .note(None::<String>)
        .files_purged_at(Some(now))
        .await?;
    update!(track {
        name: PURGED_TRACK_NAME.to_owned(),
        files_purged_at: Some(now)
    })
    .await
}

pub async fn purge_clip(mut clip: Clip) -> laravel::Result<()> {
    trash_clip(&mut clip).await?;
    delete_files(&clip).await?;
    exports::erase_copies_of_clip(&clip).await?;
    update!(clip {
        blob_path: None::<String>,
        strip_path: None::<String>,
        device_ref: None::<String>,
        note: None::<String>,
        files_purged_at: Some(laravel::now().timestamp())
    })
    .await
}

/// Runs hourly inside the web server (see `app.rs`). One replica at a time; the others skip.
pub async fn purge_expired() -> laravel::Result<()> {
    cache::lock("purge-trash", 50.minutes())?
        .get(async || purge_expired_now().await)
        .await?;
    Ok(())
}

/// One item that can't be erased (a storage hiccup, a bad path) must not block everyone else's
/// erasure, hour after hour: it is reported and retried on the next run.
async fn purge_expired_now() -> laravel::Result<()> {
    let cutoff = laravel::now().timestamp().minus(RETENTION_DAYS.days());
    let (mut purged, mut failed) = (0_u32, 0_u32);

    let tracks = Track::query()
        .filter(Track::deleted_at.lt(cutoff) & Track::files_purged_at.is_null())
        .limit(200)
        .get()
        .await?;
    for track in tracks {
        let id = track.id;
        match purge_track(track).await {
            Ok(()) => purged += 1,
            Err(error) => {
                failed += 1;
                tracing::error!(%error, track_id = %id, "could not purge a deleted track");
            }
        }
    }
    let clips = Clip::query()
        .filter(Clip::deleted_at.lt(cutoff) & Clip::files_purged_at.is_null())
        .limit(1000)
        .get()
        .await?;
    for clip in clips {
        let id = clip.id;
        match purge_clip(clip).await {
            Ok(()) => purged += 1,
            Err(error) => {
                failed += 1;
                tracing::error!(%error, clip_id = %id, "could not purge a deleted clip");
            }
        }
    }

    tracing::info!(purged, failed, "purged Recently Deleted");
    Ok(())
}

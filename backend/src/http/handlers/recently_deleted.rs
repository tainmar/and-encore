use laravel::http::NoContent;
use laravel::prelude::*;
use laravel::str::Uuid;
use laravel::time::Timestamp;
use serde::Serialize;

use crate::http::handlers::clips::{ClipResource, resource};
use crate::models::{Clip, Storage, Track, TrackMember, User};
use crate::trash;

#[derive(Serialize)]
pub struct DeletedTrack {
    pub id: Uuid,
    pub name: String,
    pub storage: Storage,
    pub clips_count: u64,
    pub deleted_at: Timestamp,
    pub purges_at: Timestamp,
}

#[derive(Serialize)]
pub struct DeletedClip {
    #[serde(flatten)]
    pub clip: ClipResource,
    pub purges_at: Timestamp,
}

#[derive(Serialize)]
pub struct RecentlyDeleted {
    pub tracks: Vec<DeletedTrack>,
    pub clips: Vec<DeletedClip>,
}

/// What this person can still restore: their own deleted tracks, and deleted clips on live tracks
/// they own or that they uploaded themselves. Newest first.
pub async fn index(Authenticated(user): Authenticated<User>) -> laravel::Result<Json<RecentlyDeleted>> {
    let tracks = deleted_tracks(&user).await?;
    let clips = deleted_clips(&user).await?;

    let mut deleted_tracks = Vec::with_capacity(tracks.len());
    for track in tracks {
        let deleted_at = track.deleted_at.expect("filtered on deleted_at");
        deleted_tracks.push(DeletedTrack {
            clips_count: track.live_clips.count(),
            id: track.id,
            name: track.name,
            storage: track.storage,
            deleted_at,
            purges_at: trash::purges_at(deleted_at),
        });
    }
    let mut deleted_clips = Vec::with_capacity(clips.len());
    for clip in clips {
        let purges_at = trash::purges_at(clip.deleted_at.expect("filtered on deleted_at"));
        deleted_clips.push(DeletedClip {
            clip: resource(clip).await?,
            purges_at,
        });
    }

    Ok(Json(RecentlyDeleted {
        tracks: deleted_tracks,
        clips: deleted_clips,
    }))
}

/// "Delete all now": erases the files of everything listed above without waiting 7 days. The
/// rows stay, soft-deleted, and leave the list.
pub async fn destroy(Authenticated(user): Authenticated<User>) -> laravel::Result<NoContent> {
    for clip in deleted_clips(&user).await? {
        trash::purge_clip(clip).await?;
    }
    for track in deleted_tracks(&user).await? {
        trash::purge_track(track).await?;
    }
    Ok(NoContent)
}

async fn deleted_tracks(user: &User) -> laravel::Result<Vec<Track>> {
    user.tracks()
        .filter(Track::deleted_at.is_not_null() & Track::files_purged_at.is_null())
        .latest(Track::deleted_at)
        .with_count(Track::live_clips)
        .get()
        .await
}

async fn deleted_clips(user: &User) -> laravel::Result<Vec<Clip>> {
    let owned = user
        .tracks()
        .filter(Track::deleted_at.is_null())
        .pluck(Track::id)
        .await?;
    let joined = TrackMember::query()
        .filter(TrackMember::user_id.eq(user.id))
        .pluck(TrackMember::track_id)
        .await?;
    Clip::query()
        .filter(
            Clip::deleted_at.is_not_null()
                & Clip::files_purged_at.is_null()
                & (Clip::track_id.is_in(&owned) | (Clip::uploaded_by.eq(user.id) & Clip::track_id.is_in(&joined))),
        )
        .latest(Clip::deleted_at)
        .limit(500)
        .get()
        .await
}

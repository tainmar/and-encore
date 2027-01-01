use laravel::prelude::*;
use serde::Serialize;

use crate::http::handlers::clips::{ClipResource, resource};
use crate::models::{Clip, Storage, Track, User};

const INBOX_PAGE: u64 = 100;

#[derive(Serialize)]
pub struct Inbox {
    pub data: Vec<ClipResource>,
    pub remaining: u64,
}

/// Clips that reached the server (agent imports) but belong to tracks stored on the device side.
/// Clips with a `device_ref` are excluded: the device already has them (a move to & encore Cloud
/// uploads them while the track is still on the device side).
/// The app drains this into iCloud or Drive, then deletes each server copy...
pub async fn index(Authenticated(user): Authenticated<User>) -> laravel::Result<Json<Inbox>> {
    let track_ids: Vec<_> = user
        .tracks()
        .filter(Track::storage.ne(Storage::AndEncoreCloud) & Track::deleted_at.is_null())
        .get()
        .await?
        .into_iter()
        .map(|track| track.id)
        .collect();

    let pending = Clip::query().filter(
        Clip::track_id.is_in(track_ids)
            & Clip::blob_path.is_not_null()
            & Clip::device_ref.is_null()
            & Clip::deleted_at.is_null(),
    );
    let remaining = pending.clone().count().await?;
    let clips = pending.order_by(Clip::filmed_on).limit(INBOX_PAGE).get().await?;

    let mut data = Vec::with_capacity(clips.len());
    for clip in clips {
        data.push(resource(clip).await?);
    }

    Ok(Json(Inbox { data, remaining }))
}

use laravel::http::UploadedFile;
use laravel::model::update;
use laravel::prelude::*;
use laravel::validation::Sometimes;

use crate::http::handlers::clips::{ClipResource, delete_files, ensure_live, ensure_not_erased, keep, resource};
use crate::http::handlers::tracks::authorize_owner;
use crate::models::{Clip, Track, User};
use crate::video;

#[laravel::input]
#[validate(authenticated)]
pub struct ClipBlob {
    #[validate(required, max_kilobytes(30720))]
    pub clip: UploadedFile,
    #[validate(mimes("jpg"), max_kilobytes(1024))]
    pub strip: Option<UploadedFile>,
}

#[laravel::input]
#[validate(authenticated)]
pub struct ImportedBlob {
    /// Where the device put the clip (CloudKit record, Drive file id)...
    #[validate(max_length(255))]
    pub device_ref: Sometimes<Option<String>>,
}

/// Attaches the video to a clip recorded without it: how the app moves an iCloud or Drive track to
/// & encore Cloud before sharing it. Re-sending replaces the stored files, so an
/// interrupted move can simply run again.
pub async fn update(
    Authenticated(user): Authenticated<User>,
    track: Track,
    mut clip: Clip,
    Valid(input): Valid<ClipBlob>,
) -> laravel::Result<Json<ClipResource>> {
    authorize_owner(&user, &track).await?;
    ensure_live(&clip)?;
    let video = video::read(input.clip.path()).await?;
    delete_files(&clip).await?;

    let stored = keep(
        &track.blob_directory(),
        clip.id,
        &input.clip,
        input.strip.as_ref(),
        &video,
    )
    .await?;
    // By query: unlike the model's own update, it doesn't fail when the clip is gone...
    update!(Clip::query().filter(Clip::id.eq(clip.id)) {
        blob_path: Some(stored.blob_path.clone()),
        strip_path: stored.strip_path.clone(),
        duration_ms: video.duration_ms,
        width: video.width,
        height: video.height,
        content_type: Some(video.content_type().to_owned()),
        byte_size: Some(stored.byte_size),
    })
    .await?;
    ensure_not_erased(clip.id, &stored).await?;
    clip.refresh().await?;

    Ok(Json(resource(clip).await?))
}

/// The device confirms it copied an inbox clip into the track's own storage, so the server copy
/// can go. This is what keeps iCloud and Drive tracks from silently living on our bucket...
pub async fn destroy(
    Authenticated(user): Authenticated<User>,
    track: Track,
    mut clip: Clip,
    Valid(input): Valid<ImportedBlob>,
) -> laravel::Result<Json<ClipResource>> {
    authorize_owner(&user, &track).await?;
    ensure_live(&clip)?;
    delete_files(&clip).await?;

    let device_ref = match input.device_ref {
        Sometimes::Present(device_ref) => device_ref,
        Sometimes::Missing => clip.device_ref.clone(),
    };
    update!(clip {
        blob_path: None::<String>,
        strip_path: None::<String>,
        content_type: None::<String>,
        byte_size: None::<i64>,
        device_ref,
    })
    .await?;

    Ok(Json(resource(clip).await?))
}

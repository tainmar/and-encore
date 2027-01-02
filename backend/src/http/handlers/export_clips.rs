use laravel::http::{NoContent, UploadedFile};
use laravel::model::update;
use laravel::prelude::*;
use laravel::storage;

use crate::http::handlers::clips::{ensure_live, keep};
use crate::http::handlers::exports::ensure_open;
use crate::models::{Clip, Export, ExportClip, User};
use crate::video;

/// A temporary copy of one clip, or nothing when the phone cannot find it (the original was
/// deleted from its storage, or never got there).
#[laravel::input]
#[validate(authenticated)]
pub struct ExportCopy {
    #[validate(max_kilobytes(30720))]
    pub clip: Option<UploadedFile>,
    #[validate(mimes("jpg"), max_kilobytes(1024))]
    pub strip: Option<UploadedFile>,
}

pub async fn update(
    Authenticated(user): Authenticated<User>,
    export: Export,
    clip: Clip,
    Valid(input): Valid<ExportCopy>,
) -> laravel::Result<NoContent> {
    ensure_open(&user, &export)?;
    laravel::abort_if(export.approved_at.is_none(), 409)?;
    ensure_live(&clip)?;
    let frame = ExportClip::query().filter(ExportClip::export_id.eq(export.id) & ExportClip::clip_id.eq(clip.id));
    laravel::abort_unless(frame.clone().exists().await?, 404)?;

    let Some(file) = &input.clip else {
        update!(frame { is_missing: true }).await?;
        return Ok(NoContent);
    };
    let video = video::read(file.path()).await?;
    let stored = keep(&export.directory(), clip.id, file, input.strip.as_ref(), &video).await?;
    update!(frame {
        path: Some(stored.blob_path.clone()),
        strip_path: stored.strip_path.clone(),
        byte_size: Some(stored.byte_size),
        is_missing: false,
    })
    .await?;

    // Whatever closes an export marks it first and erases after, so one of the two sees this copy...
    let is_wanted = Export::find(export.id).await?.is_some_and(|export| export.is_open())
        && Clip::find(clip.id).await?.is_some_and(|clip| clip.deleted_at.is_none());
    if !is_wanted {
        for path in stored.paths() {
            storage::delete(path).await?;
        }
        laravel::abort!(410, "This export is closed.");
    }

    Ok(NoContent)
}

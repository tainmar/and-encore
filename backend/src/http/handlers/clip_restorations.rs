use laravel::model::update;
use laravel::prelude::*;
use laravel::time::Timestamp;

use crate::http::handlers::clips::{ClipResource, resource};
use crate::http::handlers::tracks::authorize;
use crate::models::{Clip, Role, Track, User};

/// Same rule as deleting: the owner restores anyone's clip, a contributor only their own. 410
/// once the files have been erased.
pub async fn store(
    Authenticated(user): Authenticated<User>,
    track: Track,
    mut clip: Clip,
) -> laravel::Result<Json<ClipResource>> {
    let role = authorize(&user, &track).await?;
    laravel::abort_unless(role == Role::Owner || clip.uploaded_by == Some(user.id), 403)?;
    laravel::abort_if(clip.files_purged_at.is_some(), 410)?;
    update!(clip {
        deleted_at: None::<Timestamp>
    })
    .await?;
    Ok(Json(resource(clip).await?))
}

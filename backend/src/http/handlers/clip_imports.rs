use laravel::http::{Created, UploadedFile};
use laravel::prelude::*;
use laravel::str::Uuid;
use laravel::time::Timestamp;
use laravel::time::civil::Date;
use serde::Serialize;

use crate::http::handlers::clips::{self, NewClip};
use crate::models::{AccessToken, TokenKind, Track, User};

#[laravel::input]
#[validate(anyone)]
pub struct ImportedClip {
    #[validate(required, max_kilobytes(30720))]
    pub clip: Option<UploadedFile>,
    #[validate(mimes("jpg"), max_kilobytes(1024))]
    pub strip: Option<UploadedFile>,
    #[validate(required, date)]
    pub filmed_on: Date,
    pub captured_at: Option<Timestamp>,
    pub id: Option<Uuid>,
    #[validate(max_length(500))]
    pub note: Option<String>,
}

#[derive(Serialize)]
pub struct Imported {
    pub id: Uuid,
    pub filmed_on: Date,
    pub duration_ms: i32,
}

/// Reached through the signed link `add_clips` gives: an agent's shell can send files, but never
/// holds the agent's own token. The link stops working when it expires or the agent is disconnected.
pub async fn store(
    track: Track,
    access_token: AccessToken,
    Valid(input): Valid<ImportedClip>,
) -> laravel::Result<Created<Imported>> {
    laravel::abort_if(access_token.kind != TokenKind::Agent, 404)?;
    let user = User::find_or_fail(access_token.user_id).await?;
    let clip = NewClip {
        clip: input.clip,
        strip: input.strip,
        duration_ms: None,
        width: None,
        height: None,
        filmed_on: input.filmed_on,
        captured_at: input.captured_at,
        id: input.id,
        source: None,
        device_ref: None,
        note: input.note,
    };
    let stored = clips::add(&user, &track, clip, true).await?;

    Ok(Created(Imported {
        id: stored.id,
        filmed_on: stored.filmed_on,
        duration_ms: stored.duration_ms,
    }))
}

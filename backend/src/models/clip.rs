use laravel::model::{BelongsTo, Faker, IntoCreate, create, factory, model};
use laravel::prelude::*;
use laravel::str::Uuid;
use laravel::time::{Timestamp, civil::Date};
use serde::{Deserialize, Serialize};

use crate::models::Track;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum Source {
    Camera,
    Library,
    Api,
}

#[model]
pub struct Clip {
    pub id: Uuid,
    pub track_id: Uuid,
    pub filmed_on: Date,
    pub captured_at: Timestamp,
    pub source: Source,
    pub uploaded_by: Option<u64>,
    #[serde(skip)]
    pub blob_path: Option<String>,
    pub duration_ms: i32,
    /// As it is shown, so 1080 by 1920 for a clip filmed upright.
    pub width: i32,
    pub height: i32,
    /// Its beginning, middle and end side by side, as one JPEG.
    #[serde(skip)]
    pub strip_path: Option<String>,
    pub content_type: Option<String>,
    pub byte_size: Option<i64>,
    pub device_ref: Option<String>,
    pub note: Option<String>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
    /// Soft delete: the row is kept for good once set; only the stored files are erased.
    pub deleted_at: Option<Timestamp>,
    /// When the files went (7 days after `deleted_at`, or at once when erased). No restore after.
    #[serde(skip)]
    pub files_purged_at: Option<Timestamp>,

    #[belongs_to]
    pub track: BelongsTo<Track>,
}

#[factory(Clip)]
pub struct ClipFactory;

impl ClipFactory {
    fn definition(fake: &mut Faker) -> impl IntoCreate<Clip> {
        create!(Clip {
            track: Track::factory(),
            filmed_on: fake.past_date(8.years()),
            captured_at: laravel::now(),
            source: Source::Camera,
            duration_ms: 1500,
            width: 1080,
            height: 1920,
        })
    }
}

use std::mem;

use async_zip::base::write::ZipFileWriter;
use async_zip::{Compression, ZipDateTimeBuilder, ZipEntry, ZipEntryBuilder};
use laravel::http::Download;
use laravel::prelude::*;
use laravel::storage::{self, NotFound};
use laravel::stream::{Stream, try_stream};
use laravel::time::{Timestamp, civil::Date};
use serde::{Deserialize, Serialize};

use crate::exports::{self, Exported};
use crate::http::handlers::tracks::authorize;
use crate::models::{Export, Track, User};

const MAKE_VIDEO: &str = include_str!("../../../docs/make-video.py");
const MAX_CLIP_BYTES: u64 = 35 * 1024 * 1024;

#[derive(Deserialize)]
pub struct Range {
    pub first: i64,
    pub last: i64,
}

/// `clips.json`: with the clips next to it, everything needed to cut them together again.
/// `docs/make-video.py`, also in the zip, turns them into one MP4.
#[derive(Serialize)]
struct Listing<'a> {
    track: ListedTrack<'a>,
    clips: Vec<ListedClip<'a>>,
}

#[derive(Serialize)]
struct ListedTrack<'a> {
    name: &'a str,
}

#[derive(Serialize)]
struct ListedClip<'a> {
    file: String,
    filmed_on: Date,
    captured_at: Timestamp,
    duration_ms: i32,
    width: i32,
    height: i32,
    note: &'a Option<String>,
}

/// Clips `first` to `last` of an export. Every part lists all the clips, so unpacking them all
/// into one folder gives the same result in any order.
///
/// Reached through a signed link, so a script can use it without holding a token. The link stops
/// working when the export expires, is stopped, or its agent is disconnected.
pub async fn show(export: Export, Params(range): Params<Range>) -> laravel::Result<Download> {
    laravel::abort_unless(export.is_open(), 410)?;
    let user = User::find_or_fail(export.user_id).await?;
    let track = Track::find_or_fail(export.track_id).await?;
    authorize(&user, &track).await?;

    let mut clips = exports::available(&export).await?;
    let listing = serde_json::to_vec_pretty(&Listing {
        track: ListedTrack { name: &track.name },
        clips: clips
            .iter()
            .map(|clip| ListedClip {
                file: file_of(clip),
                filmed_on: clip.filmed_on,
                captured_at: clip.captured_at,
                duration_ms: clip.duration_ms,
                width: clip.width,
                height: clip.height,
                note: &clip.note,
            })
            .collect(),
    })?;
    clips.retain(|clip| (range.first..=range.last).contains(&clip.position));

    let name = format!("and-encore-{}-{}.zip", range.first, range.last);
    Ok(Download::try_stream(name, zip(export, listing, clips)))
}

/// Made while it downloads, one clip in memory at a time: no temporary file, nothing to erase.
fn zip(export: Export, listing: Vec<u8>, clips: Vec<Exported>) -> impl Stream<Item = laravel::Result<Vec<u8>>> {
    try_stream! {
        let today = laravel::now().date();
        let mut zip = ZipFileWriter::new(Vec::new());
        zip.write_entry_whole(entry("clips.json", today), &listing).await?;
        zip.write_entry_whole(entry("make-video.py", today), MAKE_VIDEO.as_bytes()).await?;

        for clip in clips {
            // Stopping an export also cuts the download already running...
            let is_open = Export::query().filter(Export::id.eq(export.id) & Export::open()).exists().await?;
            laravel::abort_unless(is_open, 410)?;
            let bytes = match storage::get_with_limit(&clip.path, MAX_CLIP_BYTES).await {
                // Erased since the listing was made...
                Err(error) if error.is::<NotFound>() => continue,
                bytes => bytes?,
            };
            zip.write_entry_whole(entry(&file_of(&clip), clip.filmed_on), &bytes).await?;
            // A slow client can take minutes over the next line...
            drop(bytes);
            yield mem::take(zip.inner_mut());
        }

        yield zip.close().await?;
    }
}

/// Numbered in playback order, so a plain directory listing is already the video's order.
fn file_of(clip: &Exported) -> String {
    let extension = clip.path.rsplit_once('.').map_or("mp4", |(_, extension)| extension);
    format!("clips/{:05}_{}.{extension}", clip.position, clip.filmed_on)
}

/// Clips are compressed already, so everything is stored as is. Zip dates start in 1980.
fn entry(name: &str, date: Date) -> ZipEntry {
    let date = ZipDateTimeBuilder::new()
        .year(i32::from(date.year()).clamp(1980, 2107))
        .month(date.month() as u32)
        .day(date.day() as u32);
    ZipEntryBuilder::new(name.into(), Compression::Stored)
        .last_modification_date(date.build())
        .unix_permissions(0o644)
        .build()
}

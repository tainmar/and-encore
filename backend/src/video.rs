//! What a clip's file says about itself. The server never decodes or renders video: it reads the
//! few boxes of an MP4 or QuickTime file that hold the length, the size and the codec, and refuses
//! what an iPhone couldn't play or what isn't 1 to 2 seconds long.

use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::path::Path;

use laravel::task;

pub const MIN_MS: i32 = 1000;
pub const MAX_MS: i32 = 2000;
/// Encoders end on a whole frame, so a 2-second clip can last a little longer.
const SLACK_MS: i64 = 100;
/// For a few seconds of video it takes some kilobytes.
const MAX_HEADER_BYTES: u64 = 4 * 1024 * 1024;
const MAX_SIDE: u32 = 8192;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Video {
    pub duration_ms: i32,
    /// As it is shown, so after the turn a phone held upright writes into the file.
    pub width: i32,
    pub height: i32,
    pub is_quicktime: bool,
}

impl Video {
    pub fn extension(&self) -> &'static str {
        if self.is_quicktime { "mov" } else { "mp4" }
    }

    pub fn content_type(&self) -> &'static str {
        if self.is_quicktime {
            "video/quicktime"
        } else {
            "video/mp4"
        }
    }
}

#[derive(Debug, PartialEq, thiserror::Error)]
pub enum Refusal {
    #[error("This isn't an MP4 or QuickTime video.")]
    NotAVideo,
    #[error("The clip has no video track.")]
    NoPicture,
    #[error("The clip's video is {0}. Send H.264, or HEVC tagged hvc1, which iPhones play.")]
    Codec(String),
    #[error(
        "A clip lasts 1 to 2 seconds; this file holds {0:.1}. Cut it first, and encode it again: a cut that only copies the stream keeps the rest in the file."
    )]
    Length(f64),
}

/// Reads an upload's own description of itself.
pub async fn read(path: &Path) -> laravel::Result<Video> {
    let path = path.to_owned();
    let found = task::spawn_blocking(move || File::open(path).map(|mut file| inspect(&mut file))).await??;
    match found {
        Ok(video) => Ok(video),
        Err(refusal) => laravel::abort!(422, "{refusal}"),
    }
}

pub fn inspect<R: Read + Seek>(file: &mut R) -> Result<Video, Refusal> {
    let (brand, movie) = header(file).map_err(|_| Refusal::NotAVideo)?;
    let movie = movie.ok_or(Refusal::NotAVideo)?;
    let timescale = find(&movie, b"mvhd")
        .and_then(|header| times(header, 12, 20))
        .map(|(timescale, _)| timescale)
        .ok_or(Refusal::NotAVideo)?;
    let track = boxes(&movie)
        .filter(|(kind, _)| *kind == b"trak")
        .map(|(_, track)| track)
        .find(|track| is_video(track))
        .ok_or(Refusal::NoPicture)?;
    describe(track, timescale, brand == *b"qt  ").ok_or(Refusal::NotAVideo)?
}

/// `None` for a damaged file.
fn describe(track: &[u8], timescale: u32, is_quicktime: bool) -> Option<Result<Video, Refusal>> {
    let media = find(track, b"mdia")?;
    let sample = find(find(find(media, b"minf")?, b"stbl")?, b"stsd")?;
    let codec = sample.get(12..16)?;
    if !matches!(codec, b"avc1" | b"hvc1") {
        let name = codec.iter().filter(|byte| byte.is_ascii_graphic());
        return Some(Err(Refusal::Codec(name.map(|byte| char::from(*byte)).collect())));
    }

    // What plays, and what the file holds: a cut without encoding leaves seconds in that nobody would
    // know they had sent...
    let header = find(track, b"tkhd")?;
    let shown = milliseconds(track_duration(header)?, timescale)?;
    let (media_timescale, held) = times(find(media, b"mdhd")?, 12, 20)?;
    let duration = shown.max(milliseconds(held, media_timescale)?);
    if !(i64::from(MIN_MS) - SLACK_MS..=i64::from(MAX_MS) + SLACK_MS).contains(&duration) {
        return Some(Err(Refusal::Length(duration as f64 / 1000.0)));
    }

    let (width, height) = shown_size(header)?;
    Some(Ok(Video {
        duration_ms: i32::try_from(duration).ok()?,
        width,
        height,
        is_quicktime,
    }))
}

/// The file's brand, and its `moov` box. Videos can have it at the end, so the rest is skipped.
fn header<R: Read + Seek>(file: &mut R) -> io::Result<([u8; 4], Option<Vec<u8>>)> {
    let end = file.seek(SeekFrom::End(0))?;
    let (mut position, mut brand) = (0, None);
    while position + 8 <= end {
        file.seek(SeekFrom::Start(position))?;
        let mut start = [0; 8];
        file.read_exact(&mut start)?;
        let (mut size, mut skip) = (u64::from(number(&start, 0).unwrap_or(0)), 8);
        match size {
            0 => size = end - position,
            1 => {
                let mut long = [0; 8];
                file.read_exact(&mut long)?;
                (size, skip) = (u64::from_be_bytes(long), 16);
            }
            _ => {}
        }
        if size < skip || size > end - position {
            return Err(io::ErrorKind::InvalidData.into());
        }
        match &start[4..] {
            b"ftyp" if size >= 12 => {
                let mut name = [0; 4];
                file.read_exact(&mut name)?;
                brand = Some(name);
            }
            b"moov" => {
                let length = size - skip;
                if length > MAX_HEADER_BYTES {
                    return Err(io::ErrorKind::InvalidData.into());
                }
                let mut movie = vec![0; length as usize];
                file.read_exact(&mut movie)?;
                return Ok((brand.ok_or(io::ErrorKind::InvalidData)?, Some(movie)));
            }
            // Anything else first means it isn't this kind of file at all...
            _ if brand.is_none() && !matches!(&start[4..], b"wide" | b"free" | b"skip") => break,
            _ => {}
        }
        position += size;
    }
    Ok((brand.ok_or(io::ErrorKind::InvalidData)?, None))
}

fn is_video(track: &[u8]) -> bool {
    find(track, b"mdia")
        .and_then(|media| find(media, b"hdlr"))
        .and_then(|handler| handler.get(8..12))
        == Some(b"vide")
}

/// The boxes directly inside another. Stops at the first damaged one.
fn boxes(mut data: &[u8]) -> impl Iterator<Item = (&[u8; 4], &[u8])> {
    std::iter::from_fn(move || {
        let size = number(data, 0)? as usize;
        let kind = data.get(4..8)?.try_into().ok()?;
        let size = if size == 0 { data.len() } else { size };
        let inside = data.get(8..size)?;
        data = &data[size..];
        Some((kind, inside))
    })
}

fn find<'a>(data: &'a [u8], kind: &[u8; 4]) -> Option<&'a [u8]> {
    boxes(data).find(|(each, _)| *each == kind).map(|(_, inside)| inside)
}

fn number(data: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_be_bytes(data.get(at..at + 4)?.try_into().ok()?))
}

fn long_number(data: &[u8], at: usize) -> Option<u64> {
    Some(u64::from_be_bytes(data.get(at..at + 8)?.try_into().ok()?))
}

/// Timescale and duration of an `mvhd` or `mdhd` box, whose second version has longer dates.
fn times(header: &[u8], short: usize, long: usize) -> Option<(u32, u64)> {
    if header.first()? == &1 {
        Some((number(header, long)?, long_number(header, long + 4)?))
    } else {
        Some((number(header, short)?, number(header, short + 4)?.into()))
    }
}

fn track_duration(header: &[u8]) -> Option<u64> {
    if header.first()? == &1 {
        long_number(header, 28)
    } else {
        number(header, 20).map(u64::from)
    }
}

fn milliseconds(duration: u64, timescale: u32) -> Option<i64> {
    let duration = u128::from(duration) * 1000;
    i64::try_from((duration + u128::from(timescale) / 2).checked_div(timescale.into())?).ok()
}

/// The matrix in the header turns the picture; a quarter turn swaps its sides.
fn shown_size(header: &[u8]) -> Option<(i32, i32)> {
    let matrix = if header.first()? == &1 { 52 } else { 40 };
    let is_turned = number(header, matrix)? == 0 && number(header, matrix + 4)? != 0;
    let side = |at| {
        let side = number(header, at)? >> 16;
        (1..=MAX_SIDE).contains(&side).then(|| i32::try_from(side).ok())?
    };
    let (width, height) = (side(matrix + 36)?, side(matrix + 40)?);
    Some(if is_turned { (height, width) } else { (width, height) })
}

#[cfg(test)]
mod tests {
    use std::io::Cursor;

    use super::*;

    fn fixture(name: &str) -> Vec<u8> {
        std::fs::read(format!("{}/tests/fixtures/{name}", env!("CARGO_MANIFEST_DIR"))).unwrap()
    }

    fn look(name: &str) -> Result<Video, Refusal> {
        inspect(&mut Cursor::new(fixture(name)))
    }

    #[test]
    fn reads_length_and_size_as_shown() {
        let upright = Video {
            duration_ms: 1500,
            width: 180,
            height: 320,
            is_quicktime: false,
        };
        assert_eq!(look("clip.mp4"), Ok(upright));
        assert_eq!(
            look("wide.mp4").map(|video| (video.width, video.height)),
            Ok((320, 180))
        );
        assert_eq!(
            look("turned.mov"),
            Ok(Video {
                is_quicktime: true,
                ..upright
            })
        );
        assert_eq!(look("hevc.mov").map(|video| video.duration_ms), Ok(1200));
    }

    #[test]
    fn refuses_what_is_not_a_clip() {
        assert_eq!(look("long.mp4"), Err(Refusal::Length(3.0)));
        assert_eq!(look("short.mp4"), Err(Refusal::Length(0.5)));
        // It shows 1.7 seconds and holds 2.7...
        assert!(matches!(look("stream-copy.mp4"), Err(Refusal::Length(length)) if length > 2.1));
        assert_eq!(look("hev1.mp4"), Err(Refusal::Codec("hev1".into())));
        assert_eq!(look("sound.mp4"), Err(Refusal::NoPicture));
        assert_eq!(look("strip.jpg"), Err(Refusal::NotAVideo));
        assert_eq!(inspect(&mut Cursor::new(Vec::new())), Err(Refusal::NotAVideo));
    }

    /// Anyone with an account can send any bytes: whatever they say, this only ever answers.
    #[test]
    fn damaged_files_never_panic() {
        let whole = fixture("clip.mp4");
        for end in (0..whole.len()).step_by(7) {
            let _ = inspect(&mut Cursor::new(&whole[..end]));
        }
        let movie = whole.windows(4).position(|name| name == b"moov").unwrap();
        for at in movie - 4..movie + 900 {
            for value in [0, 1, 7, 0x7f, 0xff] {
                let mut damaged = whole.clone();
                damaged[at] = value;
                let _ = inspect(&mut Cursor::new(&damaged));
            }
        }
    }
}

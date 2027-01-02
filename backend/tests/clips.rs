use app::models::{Clip, Source, Track, User};
use app::testing::fixture;
use laravel::http::client::Attachment;
use laravel::storage;
use laravel::testing::prelude::*;

async fn owner(track: &Track) -> laravel::Result<User> {
    User::find_or_fail(track.user_id).await
}

#[laravel::test]
async fn the_app_uploads_a_clip_to_a_cloud_track(app: Application) -> laravel::Result<()> {
    let disk = storage::fake("local")?;
    let track = Track::factory().on_server().create().await?;
    let user = owner(&track).await?;

    let response = app
        .post(format!("/api/v1/tracks/{}/clips", track.id))
        .acting_as(&user)
        .attach("clip", fixture("clip.mp4"))
        .attach("strip", fixture("strip.jpg"))
        .form([("filmed_on", "2025-03-14"), ("source", "camera")])
        .await;
    response
        .assert_created()
        .assert_json_path("filmed_on", "2025-03-14")
        .assert_json_path("has_blob", true)
        .assert_json_path("duration_ms", 1500)
        .assert_json_path("width", 180)
        .assert_json_path("height", 320)
        .assert_json_path("content_type", "video/mp4")
        .assert_json_missing_path("blob_path")
        .assert_json_missing_path("strip_path");
    assert!(response.json()["download_url"].is_string());
    assert!(response.json()["strip_url"].is_string());

    let clip = Clip::first_where(Clip::track_id.eq(track.id)).await?.unwrap();
    disk.assert_exists(clip.blob_path.as_deref().unwrap()).await;
    disk.assert_exists(clip.strip_path.as_deref().unwrap()).await;
    assert!(clip.blob_path.unwrap().starts_with(&track.blob_directory()));

    Ok(())
}

#[laravel::test]
async fn device_storage_tracks_record_metadata_only(app: Application) -> laravel::Result<()> {
    let track = Track::factory().create().await?;
    let user = owner(&track).await?;

    app.post(format!("/api/v1/tracks/{}/clips", track.id))
        .acting_as(&user)
        .json(json!({
            "filmed_on": "2025-03-14", "device_ref": "cloud/ABC",
            "duration_ms": 1480, "width": 1080, "height": 1920,
        }))
        .await
        .assert_created()
        .assert_json_path("duration_ms", 1480)
        .assert_json_path("has_blob", false)
        .assert_json_path("device_ref", "cloud/ABC");
    // Nobody else can know how long it is...
    app.post(format!("/api/v1/tracks/{}/clips", track.id))
        .acting_as(&user)
        .json(json!({ "filmed_on": "2025-03-14", "device_ref": "cloud/DEF" }))
        .await
        .assert_unprocessable();

    Ok(())
}

#[laravel::test]
async fn a_day_can_hold_any_number_of_clips(app: Application) -> laravel::Result<()> {
    let _disk = storage::fake("local")?;
    let track = Track::factory().on_server().create().await?;
    let user = owner(&track).await?;

    for _ in 0..5 {
        app.post(format!("/api/v1/tracks/{}/clips", track.id))
            .acting_as(&user)
            .attach("clip", fixture("clip.mp4"))
            .form([("filmed_on", "2025-03-14")])
            .await
            .assert_created();
    }

    assert_eq!(track.clips().count().await?, 5);
    let paths: std::collections::HashSet<_> = track
        .clips()
        .get()
        .await?
        .into_iter()
        .map(|clip| clip.blob_path.unwrap())
        .collect();
    assert_eq!(paths.len(), 5, "each clip gets its own file");

    Ok(())
}

#[laravel::test]
async fn retrying_an_upload_with_the_same_id_does_not_duplicate_it(app: Application) -> laravel::Result<()> {
    let _disk = storage::fake("local")?;
    let track = Track::factory().on_server().create().await?;
    let user = owner(&track).await?;
    let id = laravel::str::uuid7().to_string();

    for _ in 0..2 {
        app.post(format!("/api/v1/tracks/{}/clips", track.id))
            .acting_as(&user)
            .attach("clip", fixture("clip.mp4"))
            .form([("filmed_on", "2025-03-14"), ("id", id.as_str())])
            .await
            .assert_created()
            .assert_json_path("id", id.as_str());
    }

    assert_eq!(track.clips().count().await?, 1);

    let other = Track::factory().for_(Track::user, &user).on_server().create().await?;
    app.post(format!("/api/v1/tracks/{}/clips", other.id))
        .acting_as(&user)
        .attach("clip", fixture("clip.mp4"))
        .form([("filmed_on", "2025-03-14"), ("id", id.as_str())])
        .await
        .assert_status(409);

    Ok(())
}

#[laravel::test]
async fn only_clips_of_one_to_two_seconds_that_iphones_play_are_accepted(app: Application) -> laravel::Result<()> {
    let _disk = storage::fake("local")?;
    let track = Track::factory().on_server().create().await?;
    let user = owner(&track).await?;
    let send = async |clip: Attachment| {
        app.post(format!("/api/v1/tracks/{}/clips", track.id))
            .acting_as(&user)
            .attach("clip", clip)
            .header("accept", "application/json")
            .form([("filmed_on", "2025-03-14")])
            .await
    };

    for (file, reason) in [
        ("long.mp4", "1 to 2 seconds"),
        ("stream-copy.mp4", "1 to 2 seconds"),
        ("short.mp4", "1 to 2 seconds"),
        ("hev1.mp4", "hvc1"),
        ("sound.mp4", "no video track"),
        ("strip.jpg", "MP4 or QuickTime"),
    ] {
        send(fixture(file)).await.assert_unprocessable().assert_see(reason);
    }
    send(Attachment::fake("evil.mp4", 10)).await.assert_unprocessable();
    assert_eq!(Clip::query().count().await?, 0);

    send(fixture("hevc.mov"))
        .await
        .assert_created()
        .assert_json_path("content_type", "video/quicktime");
    // Filmed upright: the file holds it lying down, with a turn...
    send(fixture("turned.mov"))
        .await
        .assert_created()
        .assert_json_path("width", 180)
        .assert_json_path("height", 320);

    Ok(())
}

#[laravel::test]
async fn clips_page_in_capture_order_across_days(app: Application) -> laravel::Result<()> {
    let track = Track::factory().create().await?;
    let user = owner(&track).await?;
    for (day, moment) in [
        ("2025-01-02", "2025-01-02T18:00:00Z"),
        ("2025-01-01", "2025-01-01T09:00:00Z"),
        ("2025-01-02", "2025-01-02T07:00:00Z"),
        ("2025-01-02", "2025-01-02T12:00:00Z"),
    ] {
        laravel::model::create!(Clip {
            track: &track,
            filmed_on: day.parse::<laravel::time::civil::Date>()?,
            captured_at: moment.parse::<laravel::time::Timestamp>()?,
            source: Source::Camera,
            duration_ms: 1500,
            width: 1080,
            height: 1920,
        })
        .await?;
    }

    let first = app
        .get(format!("/api/v1/tracks/{}/clips?limit=2", track.id))
        .acting_as(&user)
        .await;
    first
        .assert_ok()
        .assert_json_count_at("data", 2)
        .assert_json_path("data.0.captured_at", "2025-01-01T09:00:00Z")
        .assert_json_path("data.1.captured_at", "2025-01-02T07:00:00Z");
    let cursor = first.json()["next_cursor"].as_str().unwrap().to_owned();

    app.get(format!("/api/v1/tracks/{}/clips?limit=2&cursor={cursor}", track.id))
        .acting_as(&user)
        .await
        .assert_json_count_at("data", 2)
        .assert_json_path("data.0.captured_at", "2025-01-02T12:00:00Z")
        .assert_json_path("data.1.captured_at", "2025-01-02T18:00:00Z")
        .assert_json_path("next_cursor", json!(null));

    Ok(())
}

#[laravel::test]
async fn clips_are_scoped_to_their_track(app: Application) -> laravel::Result<()> {
    let clip = Clip::factory().create().await?;
    let other_track = Track::factory().create().await?;
    let user = owner(&other_track).await?;

    app.get(format!("/api/v1/tracks/{}/clips/{}", other_track.id, clip.id))
        .acting_as(&user)
        .json(json!({}))
        .await
        .assert_not_found();

    Ok(())
}

#[laravel::test]
async fn erasing_a_track_permanently_removes_its_files(app: Application) -> laravel::Result<()> {
    let disk = storage::fake("local")?;
    let track = Track::factory().on_server().create().await?;
    let user = owner(&track).await?;

    app.post(format!("/api/v1/tracks/{}/clips", track.id))
        .acting_as(&user)
        .attach("clip", fixture("clip.mp4"))
        .form([("filmed_on", "2025-03-14")])
        .await
        .assert_created();
    let path = Clip::first_where(Clip::track_id.eq(track.id))
        .await?
        .unwrap()
        .blob_path
        .unwrap();

    app.delete(format!("/api/v1/tracks/{}?permanently=true", track.id))
        .acting_as(&user)
        .await
        .assert_no_content();

    disk.assert_missing(&path).await;
    // The rows stay, soft-deleted; only the file is gone...
    let clip = Clip::first_where(Clip::track_id.eq(track.id)).await?.unwrap();
    assert!(clip.blob_path.is_none() && clip.files_purged_at.is_some());
    assert!(Track::find_or_fail(track.id).await?.deleted_at.is_some());

    Ok(())
}

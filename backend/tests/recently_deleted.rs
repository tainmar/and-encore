use app::models::{Clip, Reminder, Track, TrackMember, User};
use app::testing::fixture;
use laravel::model::{create, update};
use laravel::storage;
use laravel::testing::prelude::*;

async fn cloud_track_with_clip(app: &Application) -> laravel::Result<(Track, User, Clip)> {
    let track = Track::factory().on_server().create().await?;
    let owner = User::find_or_fail(track.user_id).await?;
    app.post(format!("/api/v1/tracks/{}/clips", track.id))
        .acting_as(&owner)
        .attach("clip", fixture("clip.mp4"))
        .attach("strip", fixture("strip.jpg"))
        .form([("filmed_on", "2025-03-14")])
        .await
        .assert_created();
    let clip = Clip::first_where(Clip::track_id.eq(track.id)).await?.unwrap();
    Ok((track, owner, clip))
}

async fn age(days: i64, track: Option<&mut Track>, clip: Option<&mut Clip>) -> laravel::Result<()> {
    let when = Some(laravel::now().timestamp().minus(days.days()));
    if let Some(track) = track {
        update!(track { deleted_at: when }).await?;
    }
    if let Some(clip) = clip {
        update!(clip { deleted_at: when }).await?;
    }
    Ok(())
}

#[laravel::test]
async fn a_deleted_track_waits_seven_days_and_comes_back_whole(app: Application) -> laravel::Result<()> {
    let disk = storage::fake("local")?;
    let (track, owner, clip) = cloud_track_with_clip(&app).await?;

    app.delete(format!("/api/v1/tracks/{}", track.id))
        .acting_as(&owner)
        .await
        .assert_no_content();

    app.get("/api/v1/tracks").acting_as(&owner).await.assert_json_count(0);
    app.get(format!("/api/v1/tracks/{}", track.id))
        .acting_as(&owner)
        .await
        .assert_not_found();
    disk.assert_exists(clip.blob_path.as_deref().unwrap()).await;

    let response = app.get("/api/v1/recently-deleted").acting_as(&owner).await;
    response
        .assert_ok()
        .assert_json_count_at("tracks", 1)
        .assert_json_path("tracks.0.clips_count", 1);
    let listed = &response.json()["tracks"][0];
    let deleted_at = listed["deleted_at"]
        .as_str()
        .unwrap()
        .parse::<laravel::time::Timestamp>()
        .unwrap();
    let purges_at = listed["purges_at"]
        .as_str()
        .unwrap()
        .parse::<laravel::time::Timestamp>()
        .unwrap();
    assert_eq!(purges_at, deleted_at.plus(7.days()));

    app.post(format!("/api/v1/tracks/{}/restore", track.id))
        .acting_as(&owner)
        .await
        .assert_ok()
        .assert_json_path("deleted_at", serde_json::Value::Null);
    let response = app
        .get(format!("/api/v1/tracks/{}/clips", track.id))
        .acting_as(&owner)
        .await;
    response.assert_ok().assert_json_count_at("data", 1);

    Ok(())
}

#[laravel::test]
async fn a_deleted_cloud_clip_can_be_restored(app: Application) -> laravel::Result<()> {
    let _disk = storage::fake("local")?;
    let (track, owner, clip) = cloud_track_with_clip(&app).await?;

    app.delete(format!("/api/v1/tracks/{}/clips/{}", track.id, clip.id))
        .acting_as(&owner)
        .await
        .assert_no_content();

    let response = app
        .get(format!("/api/v1/tracks/{}/clips", track.id))
        .acting_as(&owner)
        .await;
    response.assert_json_count_at("data", 0);
    app.get(format!("/api/v1/tracks/{}/clips/{}", track.id, clip.id))
        .acting_as(&owner)
        .await
        .assert_not_found();

    let response = app.get("/api/v1/recently-deleted").acting_as(&owner).await;
    response.assert_json_count_at("clips", 1);
    assert!(
        response.json()["clips"][0]["download_url"].is_string(),
        "thumbnails still load"
    );

    app.post(format!("/api/v1/tracks/{}/clips/{}/restore", track.id, clip.id))
        .acting_as(&owner)
        .await
        .assert_ok();
    let response = app
        .get(format!("/api/v1/tracks/{}/clips", track.id))
        .acting_as(&owner)
        .await;
    response.assert_json_count_at("data", 1);

    Ok(())
}

#[laravel::test]
async fn device_storage_clips_cannot_be_restored(app: Application) -> laravel::Result<()> {
    let track = Track::factory().create().await?;
    let owner = User::find_or_fail(track.user_id).await?;
    let clip = Clip::factory().for_(Clip::track, &track).create().await?;

    app.delete(format!("/api/v1/tracks/{}/clips/{}", track.id, clip.id))
        .acting_as(&owner)
        .await
        .assert_no_content();

    let clip = Clip::find_or_fail(clip.id).await?;
    assert!(clip.deleted_at.is_some() && clip.files_purged_at.is_some());
    app.post(format!("/api/v1/tracks/{}/clips/{}/restore", track.id, clip.id))
        .acting_as(&owner)
        .await
        .assert_status(410);

    Ok(())
}

#[laravel::test]
async fn the_hourly_purge_erases_only_the_files_older_than_seven_days(app: Application) -> laravel::Result<()> {
    let disk = storage::fake("local")?;
    let (mut old_track, owner, old_clip) = cloud_track_with_clip(&app).await?;
    let (mut recent_track, _, _) = cloud_track_with_clip(&app).await?;
    let (_, _, mut old_loose_clip) = cloud_track_with_clip(&app).await?;
    let (_, _, mut recent_loose_clip) = cloud_track_with_clip(&app).await?;
    age(8, Some(&mut old_track), Some(&mut old_loose_clip)).await?;
    age(6, Some(&mut recent_track), Some(&mut recent_loose_clip)).await?;

    app.tick("purge-trash").await?;

    disk.assert_missing(old_clip.blob_path.as_deref().unwrap()).await;
    disk.assert_missing(old_clip.strip_path.as_deref().unwrap()).await;
    disk.assert_missing(old_loose_clip.blob_path.as_deref().unwrap()).await;
    // Rows are kept for good, soft-deleted, with no file left behind them...
    let track = Track::find_or_fail(old_track.id).await?;
    assert!(track.deleted_at.is_some() && track.files_purged_at.is_some());
    let clip = Clip::find_or_fail(old_clip.id).await?;
    assert!(clip.blob_path.is_none() && clip.files_purged_at.is_some());
    let loose = Clip::find_or_fail(old_loose_clip.id).await?;
    assert!(loose.deleted_at.is_some() && loose.blob_path.is_none() && loose.files_purged_at.is_some());
    // ...so they can no longer be restored, and leave Recently Deleted.
    app.post(format!("/api/v1/tracks/{}/restore", old_track.id))
        .acting_as(&owner)
        .await
        .assert_status(410);

    let track = Track::find_or_fail(recent_track.id).await?;
    assert!(track.files_purged_at.is_none());
    let clip = Clip::find_or_fail(recent_loose_clip.id).await?;
    assert!(clip.blob_path.is_some() && clip.files_purged_at.is_none());
    disk.assert_exists(recent_loose_clip.blob_path.as_deref().unwrap())
        .await;

    // A second run finds nothing left to do.
    app.tick("purge-trash").await?;

    Ok(())
}

#[laravel::test]
async fn items_can_be_erased_now_one_by_one_or_all_at_once(app: Application) -> laravel::Result<()> {
    let disk = storage::fake("local")?;
    let (track, owner, clip) = cloud_track_with_clip(&app).await?;

    // Already in Recently Deleted, then erased for good...
    app.delete(format!("/api/v1/tracks/{}", track.id))
        .acting_as(&owner)
        .await
        .assert_no_content();
    app.delete(format!("/api/v1/tracks/{}?permanently=true", track.id))
        .acting_as(&owner)
        .await
        .assert_no_content();
    assert!(Track::find_or_fail(track.id).await?.files_purged_at.is_some());
    disk.assert_missing(clip.blob_path.as_deref().unwrap()).await;

    let second = Track::factory().on_server().for_(Track::user, &owner).create().await?;
    app.post(format!("/api/v1/tracks/{}/clips", second.id))
        .acting_as(&owner)
        .attach("clip", fixture("clip.mp4"))
        .attach("strip", fixture("strip.jpg"))
        .form([("filmed_on", "2025-03-14")])
        .await
        .assert_created();
    let second_clip = Clip::first_where(Clip::track_id.eq(second.id)).await?.unwrap();
    app.delete(format!("/api/v1/tracks/{}/clips/{}", second.id, second_clip.id))
        .acting_as(&owner)
        .await
        .assert_no_content();
    app.delete(format!("/api/v1/tracks/{}", second.id))
        .acting_as(&owner)
        .await
        .assert_no_content();

    app.delete("/api/v1/recently-deleted")
        .acting_as(&owner)
        .await
        .assert_no_content();
    assert!(Track::find_or_fail(second.id).await?.files_purged_at.is_some());
    disk.assert_missing(second_clip.blob_path.as_deref().unwrap()).await;
    let response = app.get("/api/v1/recently-deleted").acting_as(&owner).await;
    response.assert_json_count_at("tracks", 0);
    response.assert_json_count_at("clips", 0);

    Ok(())
}

#[laravel::test]
async fn deleting_a_shared_track_hides_it_from_everyone_until_restored(app: Application) -> laravel::Result<()> {
    let _disk = storage::fake("local")?;
    let (track, owner, _) = cloud_track_with_clip(&app).await?;
    let contributor = User::factory().create().await?;
    create!(TrackMember {
        track: &track,
        user: &contributor,
        reminder: Reminder::default(),
    })
    .await?;
    let code = {
        let response = app
            .post(format!("/api/v1/tracks/{}/invites", track.id))
            .acting_as(&owner)
            .json(json!({}))
            .await;
        response.json()["code"].as_str().unwrap().to_owned()
    };

    app.delete(format!("/api/v1/tracks/{}", track.id))
        .acting_as(&owner)
        .await
        .assert_no_content();

    app.get("/api/v1/tracks")
        .acting_as(&contributor)
        .await
        .assert_json_count(0);
    app.get(format!("/api/v1/invites/{code}")).await.assert_not_found();
    // Only the owner can bring it back...
    app.post(format!("/api/v1/tracks/{}/restore", track.id))
        .acting_as(&contributor)
        .await
        .assert_not_found();

    app.post(format!("/api/v1/tracks/{}/restore", track.id))
        .acting_as(&owner)
        .await
        .assert_ok();
    app.get("/api/v1/tracks")
        .acting_as(&contributor)
        .await
        .assert_json_count(1)
        .assert_json_path("0.role", "contributor");

    Ok(())
}

#[laravel::test]
async fn contributors_see_and_restore_only_clips_they_deleted(app: Application) -> laravel::Result<()> {
    let _disk = storage::fake("local")?;
    let (track, owner, owners_clip) = cloud_track_with_clip(&app).await?;
    let contributor = User::factory().create().await?;
    create!(TrackMember {
        track: &track,
        user: &contributor,
        reminder: Reminder::default(),
    })
    .await?;
    let response = app
        .post(format!("/api/v1/tracks/{}/clips", track.id))
        .acting_as(&contributor)
        .attach("clip", fixture("clip.mp4"))
        .attach("strip", fixture("strip.jpg"))
        .form([("filmed_on", "2025-03-15")])
        .await;
    let theirs = response.json()["id"].as_str().unwrap().to_owned();

    app.delete(format!("/api/v1/tracks/{}/clips/{theirs}", track.id))
        .acting_as(&contributor)
        .await
        .assert_no_content();
    app.delete(format!("/api/v1/tracks/{}/clips/{}", track.id, owners_clip.id))
        .acting_as(&owner)
        .await
        .assert_no_content();

    let response = app.get("/api/v1/recently-deleted").acting_as(&contributor).await;
    response
        .assert_json_count_at("clips", 1)
        .assert_json_path("clips.0.id", theirs.as_str());
    app.post(format!("/api/v1/tracks/{}/clips/{}/restore", track.id, owners_clip.id))
        .acting_as(&contributor)
        .await
        .assert_forbidden();

    // The owner sees both...
    let response = app.get("/api/v1/recently-deleted").acting_as(&owner).await;
    response.assert_json_count_at("clips", 2);

    Ok(())
}

#[laravel::test]
async fn erasing_files_also_clears_the_personal_details_on_the_rows(app: Application) -> laravel::Result<()> {
    let _disk = storage::fake("local")?;
    let (mut track, owner, mut clip) = cloud_track_with_clip(&app).await?;
    let (_, _, mut loose) = cloud_track_with_clip(&app).await?;
    update!(clip {
        note: Some("Leo, first day of school".to_owned()),
        device_ref: Some("asset-1".to_owned())
    })
    .await?;
    update!(loose {
        note: Some("at grandma's".to_owned())
    })
    .await?;
    age(8, Some(&mut track), Some(&mut loose)).await?;

    app.tick("purge-trash").await?;

    let track = Track::find_or_fail(track.id).await?;
    assert_eq!(track.name, app::trash::PURGED_TRACK_NAME);
    assert_eq!(track.user_id, owner.id);
    for clip in [Clip::find_or_fail(clip.id).await?, Clip::find_or_fail(loose.id).await?] {
        assert!(clip.note.is_none() && clip.device_ref.is_none() && clip.strip_path.is_none());
        assert!(clip.files_purged_at.is_some());
    }

    Ok(())
}

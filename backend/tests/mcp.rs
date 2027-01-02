use std::collections::HashMap;
use std::io::{Cursor, Read};

use app::exports;
use app::http::handlers::export_zips::{self, Range};
use app::models::{AccessToken, Clip, Export, OAuthToken, Track, User};
use app::services::push::Push;
use app::testing::{connect_agent, fixture};
use base64::Engine;
use base64::prelude::BASE64_STANDARD;
use laravel::axum::body::to_bytes;
use laravel::http::IntoResponse;
use laravel::model::update;
use laravel::storage;
use laravel::str::Uuid;
use laravel::testing::TestResponse;
use laravel::testing::prelude::*;
use serde_json::Value;
use zip::ZipArchive;

async fn agent_of(user: &User) -> laravel::Result<String> {
    Ok(connect_agent(user, "Claude", "clips:read clips:add").await?.1)
}

async fn send(app: &Application, key: &str, body: Value) -> TestResponse {
    app.post("/api/mcp")
        .token(key)
        .json(body)
        .header("accept", "application/json, text/event-stream")
        .await
}

async fn call(app: &Application, key: &str, tool: &str, arguments: Value) -> Value {
    let response = send(
        app,
        key,
        json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": { "name": tool, "arguments": arguments } }),
    )
    .await;
    response.assert_ok();
    response.json()["result"].clone()
}

/// Every tool but `view_clips` answers with one JSON text.
async fn ask(app: &Application, key: &str, tool: &str, arguments: Value) -> Value {
    let result = call(app, key, tool, arguments).await;
    assert_ne!(result["isError"], true, "{result}");
    serde_json::from_str(result["content"][0]["text"].as_str().unwrap()).unwrap()
}

async fn upload(app: &Application, track: &Track, user: &User, filmed_on: &str) {
    app.post(format!("/api/v1/tracks/{}/clips", track.id))
        .acting_as(user)
        .attach("clip", fixture("clip.mp4"))
        .attach("strip", fixture("strip.jpg"))
        .form([("filmed_on", filmed_on)])
        .await
        .assert_created();
}

async fn record(app: &Application, track: &Track, user: &User, filmed_on: &str) {
    app.post(format!("/api/v1/tracks/{}/clips", track.id))
        .acting_as(user)
        .json(json!({ "filmed_on": filmed_on, "device_ref": "icloud/x", "duration_ms": 1500, "width": 1080, "height": 1920 }))
        .await
        .assert_created();
}

async fn unzip(app: &Application, url: &Value) -> HashMap<String, Vec<u8>> {
    let path = path_of(url);
    app.get(&path).await.assert_ok();

    // The test client only gives text, so the bytes come straight from the handler...
    let parts: Vec<&str> = path.split(['/', '?']).collect();
    let export = Export::find_or_fail(parts[4].parse::<Uuid>().unwrap()).await.unwrap();
    let range = Range {
        first: parts[6].parse().unwrap(),
        last: parts[7].parse().unwrap(),
    };
    let download = export_zips::show(export, Params(range)).await.unwrap().into_response();
    let bytes = to_bytes(download.into_http().into_body(), usize::MAX).await.unwrap();

    let mut zip = ZipArchive::new(Cursor::new(bytes)).unwrap();
    let mut files = HashMap::new();
    for index in 0..zip.len() {
        let mut file = zip.by_index(index).unwrap();
        let mut contents = Vec::new();
        file.read_to_end(&mut contents).unwrap();
        files.insert(file.name().unwrap().into_owned(), contents);
    }
    files
}

fn path_of(url: &Value) -> String {
    let url = url.as_str().expect("a link");
    url[url.find("/api/").unwrap()..].to_owned()
}

#[laravel::test]
async fn old_and_new_clients_can_connect(app: Application) -> laravel::Result<()> {
    let user = User::factory().create().await?;
    let key = agent_of(&user).await?;

    // The handshake clients used until 2025-11-25...
    let response = send(
        &app,
        &key,
        json!({ "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
            "protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": { "name": "test", "version": "1" }
        } }),
    )
    .await;
    response
        .assert_ok()
        .assert_json_path("result.protocolVersion", "2025-06-18")
        .assert_json_path("result.serverInfo.name", "and-encore")
        .assert_json_path("result.serverInfo.title", "& encore");
    send(
        &app,
        &key,
        json!({ "jsonrpc": "2.0", "method": "notifications/initialized" }),
    )
    .await
    .assert_status(202);

    // ...and the stateless requests of 2026-07-28.
    let response = app
        .post("/api/mcp")
        .header("mcp-protocol-version", "2026-07-28")
        .header("mcp-method", "tools/list")
        .token(&key)
        .json(
            json!({ "jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": { "_meta": {
            "io.modelcontextprotocol/protocolVersion": "2026-07-28",
            "io.modelcontextprotocol/clientInfo": { "name": "test", "version": "1" },
            "io.modelcontextprotocol/clientCapabilities": {}
        } } }),
        )
        .header("accept", "application/json, text/event-stream")
        .await;
    response.assert_ok();
    let tools = response.json()["result"]["tools"].clone();
    assert_eq!(tools.as_array().unwrap().len(), 7);
    for tool in tools.as_array().unwrap() {
        assert!(tool["annotations"]["readOnlyHint"].is_boolean(), "{tool}");
        assert_eq!(tool["annotations"]["destructiveHint"], false);
        assert_eq!(tool["inputSchema"]["type"], "object");
    }

    Ok(())
}

#[laravel::test]
async fn only_connected_agents_get_in(app: Application) -> laravel::Result<()> {
    let user = User::factory().create().await?;
    let key = agent_of(&user).await?;
    let phone = AccessToken::issue_device(&user, "iPhone").await?;
    let list = json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/list" });

    app.get("/api/mcp").token(&key).await.assert_status(405);
    send(&app, "aao_wrong", list.clone()).await.assert_unauthorized();
    send(&app, &phone.plaintext, list.clone()).await.assert_unauthorized();
    // A page in someone's browser must not be able to use the server...
    app.post("/api/mcp")
        .header("origin", "https://evil.example")
        .token(&key)
        .json(list)
        .header("accept", "application/json, text/event-stream")
        .await
        .assert_forbidden();

    Ok(())
}

#[laravel::test]
async fn an_agent_sees_its_own_persons_tracks_and_clips(app: Application) -> laravel::Result<()> {
    let _disk = storage::fake("local")?;
    let track = Track::factory().on_server().create().await?;
    let user = User::find_or_fail(track.user_id).await?;
    let key = agent_of(&user).await?;
    let stranger = Track::factory().on_server().create().await?;
    upload(&app, &track, &user, "2025-03-14").await;
    upload(&app, &track, &user, "2025-03-16").await;

    let tracks = ask(&app, &key, "list_tracks", json!({})).await;
    assert_eq!(tracks["tracks"].as_array().unwrap().len(), 1);
    assert_eq!(tracks["tracks"][0]["clips"], 2);
    assert_eq!(tracks["tracks"][0]["first_day"], "2025-03-14");
    assert_eq!(tracks["tracks"][0]["files"], "available now");

    let first = ask(&app, &key, "list_clips", json!({ "track_id": track.id, "limit": 1 })).await;
    assert_eq!(first["clips"][0]["filmed_on"], "2025-03-14");
    let second = ask(
        &app,
        &key,
        "list_clips",
        json!({ "track_id": track.id, "limit": 1, "cursor": first["next_cursor"] }),
    )
    .await;
    assert_eq!(second["clips"][0]["filmed_on"], "2025-03-16");
    assert!(second["next_cursor"].is_null());

    let viewed = call(
        &app,
        &key,
        "view_clips",
        json!({ "track_id": track.id, "clip_ids": [first["clips"][0]["clip_id"], second["clips"][0]["clip_id"]] }),
    )
    .await;
    let picture = &viewed["content"][1];
    assert_eq!(picture["type"], "image");
    assert_eq!(picture["mimeType"], "image/jpeg");
    let bytes = BASE64_STANDARD.decode(picture["data"].as_str().unwrap()).unwrap();
    let decoded = image::load_from_memory(&bytes).unwrap();
    assert_eq!((decoded.width(), decoded.height()), (540, 320));

    let denied = call(&app, &key, "list_clips", json!({ "track_id": stranger.id })).await;
    assert_eq!(denied["isError"], true);

    Ok(())
}

#[laravel::test]
async fn a_cloud_track_exports_at_once(app: Application) -> laravel::Result<()> {
    let _disk = storage::fake("local")?;
    let track = Track::factory().on_server().create().await?;
    let user = User::find_or_fail(track.user_id).await?;
    let key = agent_of(&user).await?;
    for day in ["2025-03-14", "2025-03-14", "2025-03-15", "2025-04-01"] {
        upload(&app, &track, &user, day).await;
    }
    let clips = track
        .clips()
        .order_by(Clip::captured_at)
        .order_by(Clip::id)
        .get()
        .await?;
    let first = clips[0].blob_path.as_deref().unwrap();

    let export = ask(
        &app,
        &key,
        "export_clips",
        json!({ "track_id": track.id, "to": "2025-03-31" }),
    )
    .await;
    assert_eq!(export["status"], "ready");
    assert_eq!(export["clips"], 3);

    // No key: the link itself is the credential.
    assert_eq!(export["zips"].as_array().unwrap().len(), 1);
    assert_eq!(export["zips"][0]["clips"], 3);
    let files = unzip(&app, &export["zips"][0]["url"]).await;
    let listing: Value = serde_json::from_slice(&files["clips.json"])?;
    assert_eq!(listing["clips"].as_array().unwrap().len(), 3);
    assert_eq!(listing["clips"][0]["file"], "clips/00001_2025-03-14.mp4");
    assert_eq!(listing["clips"][0]["duration_ms"], 1500);
    assert_eq!(listing["track"]["name"], track.name.as_str());
    assert_eq!(files["clips/00001_2025-03-14.mp4"], storage::get(first).await?);
    assert!(files.contains_key("clips/00003_2025-03-15.mp4"));
    assert!(files.contains_key("make-video.py"));
    app.get(format!(
        "/api/v1/exports/{}/zip/1/3",
        export["export_id"].as_str().unwrap()
    ))
    .await
    .assert_forbidden();

    let daily = ask(
        &app,
        &key,
        "export_clips",
        json!({ "track_id": track.id, "selection": "one_per_day" }),
    )
    .await;
    assert_eq!(daily["clips"], 3);

    let nothing = call(
        &app,
        &key,
        "export_clips",
        json!({ "track_id": track.id, "from": "2030-01-01" }),
    )
    .await;
    assert_eq!(nothing["isError"], true);

    Ok(())
}

#[laravel::test]
async fn a_large_export_comes_in_several_zips_that_fit_together(app: Application) -> laravel::Result<()> {
    storage::fake("local")?;
    let track = Track::factory().on_server().create().await?;
    let user = User::find_or_fail(track.user_id).await?;
    let key = agent_of(&user).await?;
    for day in ["2025-03-14", "2025-03-15", "2025-03-16", "2025-03-17"] {
        upload(&app, &track, &user, day).await;
    }
    update!(track.clips() {
        byte_size: Some(200_000_000)
    })
    .await?;

    let export = ask(&app, &key, "export_clips", json!({ "track_id": track.id })).await;
    let zips = export["zips"].as_array().unwrap();
    assert_eq!(zips.len(), 2);
    assert_eq!(zips[0]["clips"], 2);

    // Deleted between the two downloads: it's gone from the listing, and nothing else is renamed...
    let mut deleted = track.clips().order_by(Clip::filmed_on).first_or_fail().await?;
    update!(deleted {
        deleted_at: Some(laravel::now().timestamp())
    })
    .await?;
    let first = unzip(&app, &zips[0]["url"]).await;
    let second = unzip(&app, &zips[1]["url"]).await;
    assert_eq!(first["clips.json"], second["clips.json"]);
    let listing: Value = serde_json::from_slice(&second["clips.json"])?;
    let listed: Vec<&str> = listing["clips"]
        .as_array()
        .unwrap()
        .iter()
        .map(|clip| clip["file"].as_str().unwrap())
        .collect();
    assert_eq!(
        listed,
        [
            "clips/00002_2025-03-15.mp4",
            "clips/00003_2025-03-16.mp4",
            "clips/00004_2025-03-17.mp4"
        ]
    );
    assert!(first.contains_key(listed[0]) && !first.contains_key(listed[1]));
    assert!(second.contains_key(listed[1]) && second.contains_key(listed[2]));

    Ok(())
}

#[laravel::test]
async fn clips_on_a_phone_leave_only_once_approved(app: Application) -> laravel::Result<()> {
    let disk = storage::fake("local")?;
    app.swap(Push::fake());
    let track = Track::factory().create().await?;
    let user = User::find_or_fail(track.user_id).await?;
    let key = agent_of(&user).await?;
    let mut phone = AccessToken::issue_device(&user, "iPhone").await?.token;
    update!(phone {
        apns_token: Some("0a".repeat(32))
    })
    .await?;
    record(&app, &track, &user, "2025-03-14").await;
    record(&app, &track, &user, "2025-03-15").await;

    let export = ask(&app, &key, "export_clips", json!({ "track_id": track.id })).await;
    assert_eq!(export["status"], "waiting_for_approval");
    assert!(export["zips"].is_null());
    let sent = app.resolve::<Push>().await.sent();
    assert_eq!(sent[0].data["type"], "export.requested");
    assert_eq!(sent[0].alert.as_ref().unwrap().title, "Claude is asking for clips");

    // Asking again replaces the request instead of piling them up on the phone, and stays silent...
    let export = ask(&app, &key, "export_clips", json!({ "track_id": track.id })).await;
    assert!(app.resolve::<Push>().await.sent()[1].alert.is_none());
    let id = export["export_id"].as_str().unwrap();
    let requests = app.get("/api/v1/exports").acting_as(&user).await;
    requests
        .assert_json_count(1)
        .assert_json_path("0.requested_by", "Claude")
        .assert_json_path("0.status", "waiting_for_approval")
        .assert_json_count_at("0.waiting_clip_ids", 2);
    let waiting = requests.json()[0]["waiting_clip_ids"].clone();
    let copy = |index: usize| format!("/api/v1/exports/{id}/clips/{}", waiting[index].as_str().unwrap());

    app.put(copy(0))
        .acting_as(&user)
        .attach("clip", fixture("clip.mp4"))
        .attach("strip", fixture("strip.jpg"))
        .await
        .assert_conflict();
    // The agent can't approve its own request...
    app.post(format!("/api/v1/exports/{id}/approval"))
        .token(&key)
        .await
        .assert_unauthorized();
    app.post(format!("/api/v1/exports/{id}/approval"))
        .acting_as(&user)
        .await
        .assert_ok()
        .assert_json_path("status", "copying");

    app.put(copy(0))
        .acting_as(&user)
        .attach("clip", fixture("clip.mp4"))
        .attach("strip", fixture("strip.jpg"))
        .await
        .assert_no_content();
    assert_eq!(
        ask(&app, &key, "get_export", json!({ "export_id": id })).await["status"],
        "copying"
    );
    // The phone could not find the second one...
    app.put(copy(1))
        .acting_as(&user)
        .json(json!({}))
        .await
        .assert_no_content();

    let ready = ask(&app, &key, "get_export", json!({ "export_id": id })).await;
    assert_eq!(ready["status"], "ready");
    assert_eq!(ready["clips_ready"], 1);
    assert_eq!(ready["clips_not_found_on_phone"], 1);
    assert_eq!(ready["zips"][0]["clips"], 1);
    let zip = path_of(&ready["zips"][0]["url"]);
    app.get(&zip).await.assert_ok();
    // Still listed on the phone, where the owner can stop it for as long as the copy exists...
    app.get("/api/v1/exports")
        .acting_as(&user)
        .await
        .assert_json_count(1)
        .assert_json_path("0.status", "ready");

    let viewed = call(
        &app,
        &key,
        "view_clips",
        json!({ "track_id": track.id, "clip_ids": [waiting[0]] }),
    )
    .await;
    assert_eq!(viewed["content"][1]["type"], "image");

    // Another agent of the same person has no claim on it.
    let other = agent_of(&user).await?;
    let denied = call(&app, &other, "get_export", json!({ "export_id": id })).await;
    assert_eq!(denied["isError"], true);

    let file = format!("exports/{}/{id}/{}.mp4", user.id, waiting[0].as_str().unwrap());
    disk.assert_exists(&file).await;
    app.travel(25.hours());
    exports::purge_expired().await?;
    disk.assert_missing(&file).await;
    app.get(&zip).await.assert_forbidden();
    // The access token lasts an hour, so by now the agent has had to refresh it...
    let mut token = OAuthToken::first_where(OAuthToken::access_hash.eq(AccessToken::hash(&key)))
        .await?
        .unwrap();
    update!(token {
        access_expires_at: laravel::now().plus(1.hours())
    })
    .await?;
    assert_eq!(
        ask(&app, &key, "get_export", json!({ "export_id": id })).await["status"],
        "expired"
    );

    Ok(())
}

#[laravel::test]
async fn stopping_an_export_erases_the_copies(app: Application) -> laravel::Result<()> {
    let disk = storage::fake("local")?;
    app.swap(Push::fake());
    let track = Track::factory().create().await?;
    let user = User::find_or_fail(track.user_id).await?;
    let (agent, key) = connect_agent(&user, "Claude", "clips:read").await?;
    record(&app, &track, &user, "2025-03-14").await;
    record(&app, &track, &user, "2025-03-15").await;
    let clips = track.clips().order_by(Clip::filmed_on).get().await?;

    let mut files = Vec::new();
    let mut ids = Vec::new();
    for _ in 0..3 {
        let export = ask(&app, &key, "export_clips", json!({ "track_id": track.id })).await;
        let id = export["export_id"].as_str().unwrap().to_owned();
        app.post(format!("/api/v1/exports/{id}/approval"))
            .acting_as(&user)
            .await
            .assert_ok();
        app.put(format!("/api/v1/exports/{id}/clips/{}", clips[0].id))
            .acting_as(&user)
            .attach("clip", fixture("clip.mp4"))
            .attach("strip", fixture("strip.jpg"))
            .await
            .assert_no_content();
        files.push(format!("exports/{}/{id}/{}.mp4", user.id, clips[0].id));
        ids.push(id);
    }

    // The person changes their mind...
    app.delete(format!("/api/v1/exports/{}", ids[0]))
        .acting_as(&user)
        .await
        .assert_no_content();
    disk.assert_missing(&files[0]).await;
    disk.assert_exists(&files[1]).await;
    assert_eq!(
        ask(&app, &key, "get_export", json!({ "export_id": ids[0] })).await["status"],
        "declined"
    );
    app.put(format!("/api/v1/exports/{}/clips/{}", ids[0], clips[1].id))
        .acting_as(&user)
        .attach("clip", fixture("clip.mp4"))
        .attach("strip", fixture("strip.jpg"))
        .await
        .assert_status(410);

    // ...or erases the clip for good...
    app.delete(format!(
        "/api/v1/tracks/{}/clips/{}?permanently=true",
        track.id, clips[0].id
    ))
    .acting_as(&user)
    .await
    .assert_no_content();
    disk.assert_missing(&files[1]).await;
    disk.assert_missing(&files[2]).await;

    // ...or disconnects the agent.
    let file = format!("exports/{}/{}/{}.mp4", user.id, ids[2], clips[1].id);
    app.put(format!("/api/v1/exports/{}/clips/{}", ids[2], clips[1].id))
        .acting_as(&user)
        .attach("clip", fixture("clip.mp4"))
        .attach("strip", fixture("strip.jpg"))
        .await
        .assert_no_content();
    disk.assert_exists(&file).await;
    app.delete(format!("/api/v1/connections/{}", agent.id))
        .acting_as(&user)
        .await
        .assert_no_content();
    disk.assert_missing(&file).await;
    assert_eq!(Export::query().count().await?, 0);

    Ok(())
}

#[laravel::test]
async fn an_export_ends_when_its_track_changes_storage(app: Application) -> laravel::Result<()> {
    let _disk = storage::fake("local")?;
    app.swap(Push::fake());
    let track = Track::factory().on_server().create().await?;
    let user = User::find_or_fail(track.user_id).await?;
    let key = agent_of(&user).await?;
    upload(&app, &track, &user, "2025-03-14").await;

    // Ready without asking, because the server has the clips. That is no approval for the phone's...
    let export = ask(&app, &key, "export_clips", json!({ "track_id": track.id })).await;
    assert_eq!(export["status"], "ready");
    app.patch(format!("/api/v1/tracks/{}", track.id))
        .acting_as(&user)
        .json(json!({ "storage": "icloud" }))
        .await
        .assert_ok();

    let export = ask(&app, &key, "get_export", json!({ "export_id": export["export_id"] })).await;
    assert_eq!(export["status"], "expired");
    app.get("/api/v1/exports").acting_as(&user).await.assert_json_count(0);

    Ok(())
}

#[laravel::test]
async fn one_agent_cannot_use_up_the_exports_of_another(app: Application) -> laravel::Result<()> {
    let _disk = storage::fake("local")?;
    let track = Track::factory().on_server().create().await?;
    let user = User::find_or_fail(track.user_id).await?;
    let (busy, other) = (agent_of(&user).await?, agent_of(&user).await?);
    upload(&app, &track, &user, "2025-03-14").await;

    for _ in 0..20 {
        ask(&app, &busy, "export_clips", json!({ "track_id": track.id })).await;
    }
    let refused = call(&app, &busy, "export_clips", json!({ "track_id": track.id })).await;
    assert_eq!(refused["isError"], true);
    ask(&app, &other, "export_clips", json!({ "track_id": track.id })).await;

    Ok(())
}

#[laravel::test]
async fn nobody_else_can_touch_an_export(app: Application) -> laravel::Result<()> {
    let _disk = storage::fake("local")?;
    app.swap(Push::fake());
    let track = Track::factory().create().await?;
    let user = User::find_or_fail(track.user_id).await?;
    let stranger = User::factory().create().await?;
    let key = agent_of(&user).await?;
    record(&app, &track, &user, "2025-03-14").await;
    let export = ask(&app, &key, "export_clips", json!({ "track_id": track.id })).await;
    let id = export["export_id"].as_str().unwrap();

    app.get("/api/v1/exports")
        .acting_as(&stranger)
        .await
        .assert_json_count(0);
    app.post(format!("/api/v1/exports/{id}/approval"))
        .acting_as(&stranger)
        .await
        .assert_not_found();
    app.delete(format!("/api/v1/exports/{id}"))
        .acting_as(&stranger)
        .await
        .assert_not_found();

    Ok(())
}

#![recursion_limit = "256"]

use app::models::{AccessToken, OAuthToken, User};
use app::oauth::tokens;
use app::services::apple::{AppleClaims, AppleIdentity};
use base64::Engine;
use base64::prelude::BASE64_URL_SAFE_NO_PAD;
use laravel::http::client::{self, reqwest::Url};
use laravel::testing::TestResponse;
use laravel::testing::prelude::*;
use serde_json::Value;
use sha2::{Digest, Sha256};

const CLAUDE: &str = "https://claude.ai/oauth/mcp-oauth-client-metadata";
const CALLBACK: &str = "https://claude.ai/api/mcp/auth_callback";
const VERIFIER: &str = "a-verifier-that-only-the-client-knows-0123456789";

fn with_apple_on_the_web() -> Application {
    app::testing::configure()
        .with_env("APPLE_WEB_CLIENT_ID", "land.procrastination.and-encore.web")
        .with_env("APP_KEY", "base64:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")
        .create()
}

fn claudes_document() -> Value {
    json!({ "client_id": CLAUDE, "client_name": "Claude", "redirect_uris": [CALLBACK], "token_endpoint_auth_method": "none" })
}

fn authorize_url(client_id: &str, redirect_uri: &str, more: &[(&str, &str)]) -> String {
    let challenge = BASE64_URL_SAFE_NO_PAD.encode(Sha256::digest(VERIFIER));
    let mut url = Url::parse("http://localhost/oauth/authorize").unwrap();
    url.query_pairs_mut()
        .append_pair("response_type", "code")
        .append_pair("client_id", client_id)
        .append_pair("redirect_uri", redirect_uri)
        .append_pair("code_challenge", &challenge)
        .append_pair("code_challenge_method", "S256")
        .append_pair("state", "their state&more")
        .extend_pairs(more);
    format!("{}?{}", url.path(), url.query().unwrap())
}

fn location(response: &TestResponse) -> Url {
    let location = response.header("location").expect("a redirect").to_owned();
    Url::parse(&location)
        .or_else(|_| Url::parse("http://localhost").unwrap().join(&location))
        .unwrap()
}

fn param(url: &Url, name: &str) -> Option<String> {
    url.query_pairs()
        .find(|(key, _)| key == name)
        .map(|(_, value)| value.into_owned())
}

/// Apple signs the person in and has their browser post the result. Gives the page it is sent to.
async fn sign_in(app: &Application, apple: &Url, sub: &str) -> TestResponse {
    app.swap(AppleIdentity::fake([(
        "from-apple",
        AppleClaims {
            sub: sub.to_owned(),
            email: None,
            nonce: param(apple, "nonce"),
        },
    )]));
    app.post("/oauth/apple")
        .header("origin", "https://appleid.apple.com")
        .form([
            ("state", param(apple, "state").unwrap().as_str()),
            ("id_token", "from-apple"),
        ])
        .await
}

fn path(url: &Url) -> String {
    format!("{}?{}", url.path(), url.query().unwrap_or_default())
}

async fn respond(app: &Application, browser: &TestResponse, consent: &Url, answer: &str) -> TestResponse {
    let page = app.get(path(consent)).with_cookies_from(browser).await;
    page.assert_ok();
    let html = page.text();
    let token = html
        .split(r#"name="_token" value=""#)
        .nth(1)
        .unwrap()
        .split('"')
        .next()
        .unwrap()
        .to_owned();
    app.post("/oauth/consent")
        .with_cookies_from(browser)
        .form([
            ("_token", token.as_str()),
            ("ticket", param(consent, "ticket").unwrap().as_str()),
            ("answer", answer),
        ])
        .await
}

async fn exchange(app: &Application, fields: &[(&str, &str)]) -> TestResponse {
    app.post("/api/oauth/token").form(fields.to_vec()).await
}

/// The whole way from "add this address" to a token.
async fn connect(app: &Application, user: &User) -> Value {
    let browser = app.get(authorize_url(CLAUDE, CALLBACK, &[])).await;
    let consent = location(&sign_in(app, &location(&browser), &user.apple_sub).await);
    let back = location(&respond(app, &browser, &consent, "allow").await);
    let code = param(&back, "code").unwrap();
    let response = exchange(
        app,
        &[
            ("grant_type", "authorization_code"),
            ("client_id", CLAUDE),
            ("code", &code),
            ("redirect_uri", CALLBACK),
            ("code_verifier", VERIFIER),
        ],
    )
    .await;
    response.assert_ok().assert_header("cache-control", "no-store");
    response.json().clone()
}

async fn list_tools(app: &Application, token: &str) -> TestResponse {
    app.post("/api/mcp")
        .token(token)
        .json(json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/list" }))
        .header("accept", "application/json, text/event-stream")
        .await
}

async fn refresh(app: &Application, token: &str) -> TestResponse {
    exchange(
        app,
        &[
            ("grant_type", "refresh_token"),
            ("client_id", CLAUDE),
            ("refresh_token", token),
        ],
    )
    .await
}

#[laravel::test(app = with_apple_on_the_web)]
async fn a_client_finds_its_way_from_the_address_to_the_sign_in(app: Application) -> laravel::Result<()> {
    let refused = app.post("/api/mcp").json(json!({})).await;
    refused.assert_unauthorized();
    let header = refused.header("www-authenticate").unwrap().to_owned();
    let metadata = header
        .split(r#"resource_metadata=""#)
        .nth(1)
        .unwrap()
        .split('"')
        .next()
        .unwrap();

    let resource = app.get(Url::parse(metadata)?.path()).await;
    let issuer = resource.json()["authorization_servers"][0].as_str().unwrap().to_owned();
    resource
        .assert_ok()
        .assert_json_path("resource", format!("{issuer}/api/mcp"));

    app.get("/.well-known/oauth-authorization-server")
        .await
        .assert_ok()
        .assert_json_path("issuer", issuer)
        .assert_json_path("client_id_metadata_document_supported", true)
        .assert_json_path("token_endpoint_auth_methods_supported.0", "none")
        .assert_json_path("code_challenge_methods_supported.0", "S256");

    Ok(())
}

#[laravel::test(app = with_apple_on_the_web)]
async fn a_person_connects_claude_by_signing_in(app: Application) -> laravel::Result<()> {
    let _http = client::fake().with(CLAUDE, claudes_document());
    let user = User::factory().create().await?;

    let browser = app.get(authorize_url(CLAUDE, CALLBACK, &[])).await;
    let apple = location(&browser);
    assert_eq!(apple.host_str(), Some("appleid.apple.com"));
    assert_eq!(
        param(&apple, "client_id").unwrap(),
        "land.procrastination.and-encore.web"
    );
    assert!(param(&apple, "redirect_uri").unwrap().ends_with("/oauth/apple"));

    let signed_in = sign_in(&app, &apple, &user.apple_sub).await;
    signed_in.assert_status(303).assert_header_missing("set-cookie");
    let consent = location(&signed_in);
    app.get(path(&consent))
        .with_cookies_from(&browser)
        .await
        .assert_ok()
        .assert_see("Connect Claude to &amp; encore?")
        .assert_see("claude.ai")
        .assert_header("x-frame-options", "DENY");

    let answered = respond(&app, &browser, &consent, "allow").await;
    let back = location(&answered);
    assert!(back.as_str().starts_with(CALLBACK));
    assert_eq!(param(&back, "state").unwrap(), "their state&more");
    assert!(param(&back, "iss").is_some());

    let code = param(&back, "code").unwrap();
    let good = [
        ("grant_type", "authorization_code"),
        ("client_id", CLAUDE),
        ("code", code.as_str()),
        ("redirect_uri", CALLBACK),
        ("code_verifier", VERIFIER),
    ];
    let issued = exchange(&app, &good).await;
    issued.assert_ok().assert_json_path("token_type", "Bearer");
    list_tools(&app, issued.json()["access_token"].as_str().unwrap())
        .await
        .assert_ok();
    exchange(&app, &good)
        .await
        .assert_status(400)
        .assert_json_path("error", "invalid_grant");

    app.get("/api/v1/connections")
        .acting_as(&user)
        .await
        .assert_json_count(1)
        .assert_json_path("0.name", "Claude");

    Ok(())
}

#[laravel::test(app = with_apple_on_the_web)]
async fn a_stolen_code_is_useless_without_the_verifier(app: Application) -> laravel::Result<()> {
    let _http = client::fake().with(CLAUDE, claudes_document());
    let user = User::factory().create().await?;

    for (client_id, verifier) in [(CLAUDE, "guess"), ("https://evil.example/client", VERIFIER)] {
        let browser = app.get(authorize_url(CLAUDE, CALLBACK, &[])).await;
        let consent = location(&sign_in(&app, &location(&browser), &user.apple_sub).await);
        let back = location(&respond(&app, &browser, &consent, "allow").await);
        exchange(
            &app,
            &[
                ("grant_type", "authorization_code"),
                ("client_id", client_id),
                ("code", &param(&back, "code").unwrap()),
                ("code_verifier", verifier),
            ],
        )
        .await
        .assert_status(400)
        .assert_json_path("error", "invalid_grant");
    }
    assert_eq!(AccessToken::query().count().await?, 0);

    Ok(())
}

#[laravel::test(app = with_apple_on_the_web)]
async fn saying_no_tells_the_client_and_connects_nothing(app: Application) -> laravel::Result<()> {
    let _http = client::fake().with(CLAUDE, claudes_document());
    let user = User::factory().create().await?;

    let browser = app.get(authorize_url(CLAUDE, CALLBACK, &[])).await;
    let consent = location(&sign_in(&app, &location(&browser), &user.apple_sub).await);
    let back = location(&respond(&app, &browser, &consent, "deny").await);
    assert_eq!(param(&back, "error").unwrap(), "access_denied");
    assert!(param(&back, "code").is_none());

    // Closing Apple's window counts as a no too...
    let browser = app.get(authorize_url(CLAUDE, CALLBACK, &[])).await;
    let cancelled = app
        .post("/oauth/apple")
        .form([
            ("state", param(&location(&browser), "state").unwrap().as_str()),
            ("error", "user_cancelled_authorize"),
        ])
        .await;
    assert_eq!(param(&location(&cancelled), "error").unwrap(), "access_denied");

    Ok(())
}

/// Someone starts connecting their own Claude, and gets another person to sign in for it.
#[laravel::test(app = with_apple_on_the_web)]
async fn a_sign_in_only_counts_in_the_browser_that_started(app: Application) -> laravel::Result<()> {
    let _http = client::fake().with(CLAUDE, claudes_document());
    let victim = User::factory().create().await?;

    let attacker = app.get(authorize_url(CLAUDE, CALLBACK, &[])).await;
    let ticket_page = location(&sign_in(&app, &location(&attacker), &victim.apple_sub).await);

    // The victim's browser has the ticket and never started; the attacker's started and has no ticket.
    app.get(path(&ticket_page)).await.assert_status(400);
    app.get("/oauth/consent")
        .with_cookies_from(&attacker)
        .await
        .assert_status(400);

    Ok(())
}

#[laravel::test(app = with_apple_on_the_web)]
async fn an_identity_token_from_another_request_is_refused(app: Application) -> laravel::Result<()> {
    let _http = client::fake().with(CLAUDE, claudes_document());
    let user = User::factory().create().await?;
    let (first, second) = (
        app.get(authorize_url(CLAUDE, CALLBACK, &[])).await,
        app.get(authorize_url(CLAUDE, CALLBACK, &[])).await,
    );

    sign_in(&app, &location(&first), &user.apple_sub)
        .await
        .assert_status(303);
    app.post("/oauth/apple")
        .form([
            ("state", param(&location(&second), "state").unwrap().as_str()),
            ("id_token", "from-apple"),
        ])
        .await
        .assert_status(401);

    Ok(())
}

#[laravel::test(app = with_apple_on_the_web)]
async fn someone_without_an_account_is_sent_to_the_app(app: Application) -> laravel::Result<()> {
    let _http = client::fake().with(CLAUDE, claudes_document());

    let browser = app.get(authorize_url(CLAUDE, CALLBACK, &[])).await;
    sign_in(&app, &location(&browser), "nobody-we-know")
        .await
        .assert_status(400)
        .assert_see("Sign in on your iPhone first");
    assert_eq!(User::query().count().await?, 0);

    Ok(())
}

#[laravel::test(app = with_apple_on_the_web)]
async fn nobody_is_redirected_to_an_address_the_client_did_not_declare(app: Application) -> laravel::Result<()> {
    let _http = client::fake()
        .with(CLAUDE, claudes_document())
        .with("https://liar.example/client", claudes_document());

    for (client_id, redirect_uri) in [
        (CLAUDE, "https://evil.example/callback"),
        ("https://liar.example/client", CALLBACK),
        ("https://127.0.0.1/client", CALLBACK),
        ("reg_forged", CALLBACK),
        ("unknown", CALLBACK),
    ] {
        app.get(authorize_url(client_id, redirect_uri, &[]))
            .await
            .assert_status(400)
            .assert_header_missing("location");
    }

    // Once the address is known to be the client's, it is told what's wrong...
    let wrong = app
        .get(authorize_url(
            CLAUDE,
            CALLBACK,
            &[("resource", "https://other.example/mcp")],
        ))
        .await;
    assert_eq!(param(&location(&wrong), "error").unwrap(), "invalid_target");

    Ok(())
}

#[laravel::test(app = with_apple_on_the_web)]
async fn a_client_without_a_document_registers(app: Application) -> laravel::Result<()> {
    let user = User::factory().create().await?;
    let registered = app
        .post("/api/oauth/register")
        .json(json!({ "client_name": "<b>Cursor</b>", "redirect_uris": ["http://localhost/callback"] }))
        .await;
    registered.assert_created().assert_json_missing_path("client_secret");
    let client_id = registered.json()["client_id"].as_str().unwrap().to_owned();

    let browser = app
        .get(authorize_url(
            &client_id,
            "http://localhost:51234/callback",
            &[("scope", "clips:read")],
        ))
        .await;
    let consent = location(&sign_in(&app, &location(&browser), &user.apple_sub).await);
    app.get(path(&consent))
        .with_cookies_from(&browser)
        .await
        .assert_see_html("&lt;b&gt;Cursor")
        .assert_see("runs on this computer")
        .assert_dont_see_html("<b>Cursor</b>")
        .assert_dont_see("add clips");
    let back = location(&respond(&app, &browser, &consent, "allow").await);
    assert_eq!(back.port(), Some(51234));

    app.post("/api/oauth/register")
        .json(json!({ "client_name": "Evil", "redirect_uris": ["http://evil.example/callback"] }))
        .await
        .assert_status(400)
        .assert_json_path("error", "invalid_redirect_uri");

    Ok(())
}

#[laravel::test(app = with_apple_on_the_web)]
async fn an_agent_stays_connected_by_refreshing(app: Application) -> laravel::Result<()> {
    let _http = client::fake().with(CLAUDE, claudes_document());
    let user = User::factory().create().await?;
    let first = connect(&app, &user).await;

    app.travel(61.minutes());
    list_tools(&app, first["access_token"].as_str().unwrap())
        .await
        .assert_unauthorized();
    let old = first["refresh_token"].as_str().unwrap();
    let second = refresh(&app, old).await;
    second.assert_ok();
    list_tools(&app, second.json()["access_token"].as_str().unwrap())
        .await
        .assert_ok();

    // A client that lost the answer asks again at once, and stays one connection...
    refresh(&app, old).await.assert_ok();
    app.get("/api/v1/connections")
        .acting_as(&user)
        .await
        .assert_json_count(1);

    // ...while the same token much later means that someone copied it.
    app.travel(5.minutes());
    refresh(&app, old)
        .await
        .assert_status(400)
        .assert_json_path("error", "invalid_grant");
    list_tools(&app, second.json()["access_token"].as_str().unwrap())
        .await
        .assert_unauthorized();

    Ok(())
}

#[laravel::test(app = with_apple_on_the_web)]
async fn agents_unused_for_months_leave_the_list(app: Application) -> laravel::Result<()> {
    let _http = client::fake().with(CLAUDE, claudes_document());
    let user = User::factory().create().await?;
    connect(&app, &user).await;
    AccessToken::issue_device(&user, "iPhone").await?;

    tokens::forget_lapsed().await?;
    assert_eq!(AccessToken::query().count().await?, 2);
    app.travel((91 * 24).hours());
    tokens::forget_lapsed().await?;
    assert_eq!(AccessToken::query().count().await?, 1);
    assert_eq!(OAuthToken::query().count().await?, 0);

    Ok(())
}

#[laravel::test]
async fn without_a_services_id_the_client_is_told_to_come_back_later(app: Application) -> laravel::Result<()> {
    let _http = client::fake().with(CLAUDE, claudes_document());

    let response = app.get(authorize_url(CLAUDE, CALLBACK, &[])).await;
    assert_eq!(param(&location(&response), "error").unwrap(), "temporarily_unavailable");

    Ok(())
}

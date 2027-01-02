use laravel::testing::prelude::*;

fn on_the_app_store() -> Application {
    app::testing::configure()
        .with_env("APP_STORE_URL", "https://apps.apple.com/app/id1")
        .create()
}

#[laravel::test]
async fn the_home_page_says_the_app_is_coming_and_sets_no_cookie(app: Application) -> laravel::Result<()> {
    app.get("/")
        .await
        .assert_ok()
        .assert_see("Coming soon to the App Store")
        .assert_see("/api/mcp")
        .assert_dont_see("API key")
        .assert_dont_see("aed_")
        .assert_dont_see("{{")
        .assert_header_missing("set-cookie");

    Ok(())
}

#[laravel::test(app = on_the_app_store)]
async fn the_home_page_links_to_the_app_store_once_it_is_there(app: Application) -> laravel::Result<()> {
    app.get("/")
        .await
        .assert_ok()
        .assert_see("https://apps.apple.com/app/id1")
        .assert_dont_see("Coming soon");

    Ok(())
}

#[laravel::test]
async fn agents_find_their_guide_and_the_script_that_cuts_clips(app: Application) -> laravel::Result<()> {
    app.get("/api/agents.md")
        .await
        .assert_ok()
        .assert_see("/api/cut-clips.py");
    app.get("/api/cut-clips.py")
        .await
        .assert_ok()
        .assert_see("#!/usr/bin/env python3");

    Ok(())
}

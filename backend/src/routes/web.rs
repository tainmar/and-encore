use laravel::cookie::EncryptCookies;
use laravel::http::middleware::{CacheHeaders, PreventRequestForgery, Throttle};
use laravel::prelude::*;
use laravel::session::StartSession;

use crate::http::handlers::{app_links, home, oauth_apple, oauth_authorizations, oauth_metadata};

pub fn routes(route: &mut Router) {
    // The same page for everyone, so it sets no cookie and a visit writes no session row...
    route
        .get("/", home::show)
        .without_middleware::<EncryptCookies>()
        .without_middleware::<StartSession>()
        .without_middleware::<PreventRequestForgery>()
        .middleware(CacheHeaders::new().public().max_age(5.minutes()).etag());
    route.get("/.well-known/apple-app-site-association", app_links::association);
    route.get("/join/{code}", app_links::join);

    // Connecting an agent: how its client finds the sign-in, then what the person goes through...
    route.get("/.well-known/oauth-protected-resource", oauth_metadata::resource);
    route.get(
        "/.well-known/oauth-protected-resource/api/mcp",
        oauth_metadata::resource,
    );
    route.get("/.well-known/oauth-authorization-server", oauth_metadata::server);
    route
        .middleware(Throttle::per_minute(30).bucket("connect"))
        .group(|route| {
            route.get("/oauth/authorize", oauth_authorizations::create);
            route.get("/oauth/consent", oauth_authorizations::show);
            route.post("/oauth/consent", oauth_authorizations::store);
            // A post from Apple's site carries no cookie. Starting a session would replace the one that
            // is waiting; the identity token and its nonce are what protects this route...
            route
                .post("/oauth/apple", oauth_apple::store)
                .without_middleware::<EncryptCookies>()
                .without_middleware::<StartSession>()
                .without_middleware::<PreventRequestForgery>();
        });

    route.fallback(async || laravel::abort(404));
}

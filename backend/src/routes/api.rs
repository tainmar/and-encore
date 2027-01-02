use laravel::auth::Authenticate;
use laravel::http::middleware::{LimitUploads, Throttle, Timeout, ValidateSignature};
use laravel::prelude::*;

use crate::http::guards::{Agents, DeviceTokens};
use crate::http::handlers::{
    apple_sessions, clip_blobs, clip_imports, clip_restorations, clips, connections, device_tokens, export_approvals,
    export_clips, export_zips, exports, inbox, invitation_acceptances, invitations, invites, mcp, me, members,
    oauth_clients, oauth_tokens, push_tokens, recently_deleted, track_restorations, tracks,
};
use crate::http::middleware::{invite_to_sign_in, throttle_tokens};

const AGENTS_GUIDE: &str = include_str!("../../docs/agents.md");
const CUT_CLIPS: &str = include_str!("../../docs/cut-clips.py");

/// The usual 30 seconds is too short to receive a clip over a slow connection, or to erase years of
/// them from the bucket one by one...
fn slow() -> Timeout {
    Timeout::after(10.minutes())
}

pub fn routes(route: &mut Router) {
    route.get("/agents.md", async || {
        ([("content-type", "text/markdown; charset=utf-8")], AGENTS_GUIDE)
    });
    // What agents run to cut long videos into clips and send them...
    route.get("/cut-clips.py", async || {
        ([("content-type", "text/x-python; charset=utf-8")], CUT_CLIPS)
    });

    // One endpoint for every MCP client; the protocol negotiates its own version...
    route
        .any("/mcp", mcp::store)
        .middleware(invite_to_sign_in)
        .middleware(Authenticate::via::<Agents>())
        .middleware(throttle_tokens);
    route
        .post("/oauth/token", oauth_tokens::store)
        .middleware(Throttle::per_minute(120).bucket("oauth-token"));
    route
        .post("/oauth/register", oauth_clients::store)
        .middleware(Throttle::per_minute(30).bucket("oauth-register"));

    route.prefix("/v1").group(|route| {
        route
            .post("/auth/apple", apple_sessions::store)
            .middleware(Throttle::per_minute(10).bucket("auth"));

        // Public so the app can show "Join Léo by Ada?" before anyone signs in; throttled against code guessing...
        route
            .get("/invites/{code}", invitations::show)
            .middleware(Throttle::per_minute(30).bucket("invites"));

        // The signature is the credential, so whatever downloads the clips never needs a token.
        // Up to 500 MB each, and Railway bills what the server sends...
        route
            .get("/exports/{export}/zip/{first}/{last}", export_zips::show)
            .middleware((Throttle::per_hour(60).bucket("zips"), ValidateSignature));

        // The same for the clips an agent sends in...
        route
            .post("/tracks/{track}/imports/{access_token}", clip_imports::store)
            .without_scoped_bindings()
            .middleware((
                Throttle::per_minute(120).bucket("imports"),
                ValidateSignature,
                LimitUploads::megabytes(35),
                slow(),
            ));

        // The app...
        route
            .middleware(Authenticate::via::<DeviceTokens>())
            .middleware(throttle_tokens)
            .scope_bindings()
            .group(|route| {
                route.get("/me", me::show);
                route.get("/tracks", tracks::index);
                route.post("/tracks", tracks::store);
                route.get("/tracks/{track}", tracks::show);
                route.get("/tracks/{track}/clips", clips::index);
                route
                    .post("/tracks/{track}/clips", clips::store)
                    .middleware((LimitUploads::megabytes(35), slow()));
                route.get("/tracks/{track}/clips/{clip}", clips::show);
                route.get("/tracks/{track}/members", members::index);
                route.delete("/me", me::destroy);
                route.delete("/auth/token", device_tokens::destroy);
                route.put("/auth/token/push", push_tokens::update);
                route.delete("/auth/token/push", push_tokens::destroy);
                route.patch("/tracks/{track}", tracks::update).middleware(slow());
                route.delete("/tracks/{track}", tracks::destroy).middleware(slow());
                route.post("/tracks/{track}/restore", track_restorations::store);
                route.post("/tracks/{track}/clips/{clip}/restore", clip_restorations::store);
                route.get("/recently-deleted", recently_deleted::index);
                route
                    .delete("/recently-deleted", recently_deleted::destroy)
                    .middleware(slow());
                route.patch("/tracks/{track}/clips/{clip}", clips::update);
                route.delete("/tracks/{track}/clips/{clip}", clips::destroy);
                route
                    .put("/tracks/{track}/clips/{clip}/blob", clip_blobs::update)
                    .middleware((LimitUploads::megabytes(35), slow()));
                route.delete("/tracks/{track}/clips/{clip}/blob", clip_blobs::destroy);
                route.get("/tracks/{track}/invites", invites::index);
                route.post("/tracks/{track}/invites", invites::store);
                route.delete("/tracks/{track}/invites/{track_invite}", invites::destroy);
                route.delete("/tracks/{track}/members/{track_member}", members::destroy);
                route
                    .post("/invites/{code}/accept", invitation_acceptances::store)
                    .middleware(Throttle::per_minute(30).bucket("invites"));
                route.get("/inbox", inbox::index);
                route.get("/exports", exports::index);
                route.delete("/exports/{export}", exports::destroy).middleware(slow());
                route.post("/exports/{export}/approval", export_approvals::store);
                // The handler checks that the clip is part of the export...
                route
                    .put("/exports/{export}/clips/{clip}", export_clips::update)
                    .without_scoped_bindings()
                    .middleware((LimitUploads::megabytes(35), slow()));
                route.get("/connections", connections::index);
                route
                    .delete("/connections/{access_token}", connections::destroy)
                    .middleware(slow());
            });
    });
}

//! Signing an agent in: the OAuth 2.1 server the MCP server points its clients to. A person adds
//! the address of the MCP server to Claude, signs in with Apple in the browser, and allows it. They
//! never see a key.
//!
//! Follows the MCP authorization spec of 2026-07-28: clients name themselves with a metadata document
//! (`clients`), PKCE is required, access tokens last an hour and refresh tokens change on every use
//! (`tokens`). `authorizations` holds what is remembered while the person signs in.

pub mod authorizations;
pub mod clients;
pub mod tokens;

use laravel::http::IntoResponse;
use laravel::prelude::*;
use laravel::url;
use serde_json::json;

/// Look at tracks and clips, and ask the phone for copies.
pub const READ: &str = "clips:read";
/// Create tracks and add clips to them. Nothing an agent holds can delete.
pub const ADD: &str = "clips:add";
pub const SCOPES: [&str; 2] = [READ, ADD];

pub fn issuer() -> String {
    url::to("").trim_end_matches('/').to_owned()
}

/// The MCP server's address, exactly as people enter it: clients compare the two.
pub fn resource() -> String {
    url::to("/api/mcp")
}

/// Unknown scopes are dropped. Asking for none in particular means asking for all of them.
pub fn scopes(requested: Option<&str>) -> Vec<String> {
    let requested: Vec<&str> = requested.unwrap_or_default().split_whitespace().collect();
    let known = SCOPES.iter().filter(|scope| requested.contains(*scope));
    let granted: Vec<String> = known.map(|scope| (*scope).to_owned()).collect();
    if granted.is_empty() {
        return SCOPES.map(str::to_owned).to_vec();
    }
    granted
}

/// What an OAuth client understands. Clients act on the code: `invalid_grant` makes them sign in again.
#[derive(Debug)]
pub struct OAuthError {
    pub code: &'static str,
    pub description: &'static str,
}

impl OAuthError {
    pub fn new(code: &'static str, description: &'static str) -> Self {
        OAuthError { code, description }
    }
}

impl IntoResponse for OAuthError {
    fn into_response(self) -> Response {
        Json(json!({ "error": self.code, "error_description": self.description }))
            .with_status(400)
            .with_header("cache-control", "no-store")
    }
}

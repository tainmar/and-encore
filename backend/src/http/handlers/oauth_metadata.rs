use laravel::prelude::*;
use serde_json::{Value, json};

use crate::oauth::{self, SCOPES};

/// RFC 9728: which server signs people in for the MCP server.
pub async fn resource() -> Json<Value> {
    Json(json!({
        "resource": oauth::resource(),
        "authorization_servers": [oauth::issuer()],
        "scopes_supported": SCOPES,
        "bearer_methods_supported": ["header"],
        "resource_name": "& encore",
    }))
}

pub fn resource_url() -> String {
    laravel::url::to("/.well-known/oauth-protected-resource/api/mcp")
}

/// RFC 8414: how to sign in. Claude picks its metadata document over registering only when both
/// `client_id_metadata_document_supported` and `none` are here.
pub async fn server() -> Json<Value> {
    let issuer = oauth::issuer();
    Json(json!({
        "issuer": issuer,
        "authorization_endpoint": format!("{issuer}/oauth/authorize"),
        "token_endpoint": format!("{issuer}/api/oauth/token"),
        "registration_endpoint": format!("{issuer}/api/oauth/register"),
        "scopes_supported": SCOPES,
        "response_types_supported": ["code"],
        "response_modes_supported": ["query"],
        "grant_types_supported": ["authorization_code", "refresh_token"],
        "token_endpoint_auth_methods_supported": ["none"],
        "code_challenge_methods_supported": ["S256"],
        "client_id_metadata_document_supported": true,
        "authorization_response_iss_parameter_supported": true,
    }))
}

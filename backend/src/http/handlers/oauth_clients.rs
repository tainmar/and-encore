use laravel::prelude::*;
use serde_json::json;

use crate::oauth::OAuthError;
use crate::oauth::clients;

#[laravel::input]
#[validate(anyone)]
pub struct Registration {
    pub client_name: Option<String>,
    #[serde(default)]
    pub redirect_uris: Vec<String>,
}

/// Dynamic registration (RFC 7591), for clients that don't publish a metadata document yet.
pub async fn store(Valid(input): Valid<Registration>) -> laravel::Result<Response> {
    let Some(client) = clients::register(input.client_name, input.redirect_uris)? else {
        return Ok(OAuthError::new(
            "invalid_redirect_uri",
            "Give 1 to 10 redirect_uris: https, http on localhost, or an app's own scheme.",
        )
        .into_response());
    };

    Ok(Json(json!({
        "client_id": client.client_id,
        "client_id_issued_at": laravel::now().timestamp().as_second(),
        "client_name": client.client_name,
        "redirect_uris": client.redirect_uris,
        "grant_types": ["authorization_code", "refresh_token"],
        "response_types": ["code"],
        "token_endpoint_auth_method": "none",
    }))
    .with_status(201)
    .with_header("cache-control", "no-store"))
}

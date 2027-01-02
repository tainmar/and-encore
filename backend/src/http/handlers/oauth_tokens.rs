use base64::Engine;
use base64::prelude::BASE64_URL_SAFE_NO_PAD;
use laravel::prelude::*;
use sha2::{Digest, Sha256};

use crate::models::User;
use crate::oauth::tokens::{self, IssuedTokens};
use crate::oauth::{self, OAuthError, authorizations};

/// Everything is optional here so that a client missing a field gets an OAuth error, not a 422.
#[laravel::input]
#[validate(anyone)]
pub struct TokenRequest {
    pub grant_type: Option<String>,
    pub client_id: Option<String>,
    pub code: Option<String>,
    pub redirect_uri: Option<String>,
    pub code_verifier: Option<String>,
    pub refresh_token: Option<String>,
    pub resource: Option<String>,
}

pub async fn store(Valid(input): Valid<TokenRequest>) -> laravel::Result<Response> {
    Ok(match issue(input).await? {
        Ok(tokens) => Json(tokens).with_header("cache-control", "no-store"),
        Err(error) => error.into_response(),
    })
}

async fn issue(input: TokenRequest) -> laravel::Result<Result<IssuedTokens, OAuthError>> {
    let Some(client_id) = input.client_id else {
        return Ok(Err(OAuthError::new("invalid_request", "client_id is missing.")));
    };
    if input.resource.is_some_and(|resource| !is_our_resource(&resource)) {
        return Ok(Err(OAuthError::new(
            "invalid_target",
            "Tokens here only open the & encore MCP server.",
        )));
    }

    match input.grant_type.as_deref() {
        Some("authorization_code") => {
            let (Some(code), Some(verifier)) = (input.code, input.code_verifier) else {
                return Ok(Err(OAuthError::new(
                    "invalid_request",
                    "code or code_verifier is missing.",
                )));
            };
            let refused = OAuthError::new("invalid_grant", "This code is wrong, expired or already used.");
            let Some(grant) = authorizations::redeem(&code).await? else {
                return Ok(Err(refused));
            };
            let asked = &grant.authorization;
            let is_same_client = asked.client.client_id == client_id
                && input.redirect_uri.is_none_or(|uri| uri == asked.redirect_uri)
                && challenge(&verifier) == asked.code_challenge;
            if !is_same_client {
                return Ok(Err(refused));
            }
            let Some(user) = User::find(grant.user_id).await? else {
                return Ok(Err(refused));
            };
            Ok(Ok(tokens::connect(&user, &grant).await?))
        }
        Some("refresh_token") => {
            let Some(refresh_token) = input.refresh_token else {
                return Ok(Err(OAuthError::new("invalid_request", "refresh_token is missing.")));
            };
            tokens::refresh(&refresh_token, &client_id).await
        }
        _ => Ok(Err(OAuthError::new(
            "unsupported_grant_type",
            "Use authorization_code or refresh_token.",
        ))),
    }
}

/// Some clients name the server without its path; there is only one MCP server here either way.
pub fn is_our_resource(resource: &str) -> bool {
    let resource = resource.trim_end_matches('/');
    resource.eq_ignore_ascii_case(&oauth::resource()) || resource.eq_ignore_ascii_case(&oauth::issuer())
}

/// PKCE, S256.
fn challenge(verifier: &str) -> String {
    BASE64_URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()))
}

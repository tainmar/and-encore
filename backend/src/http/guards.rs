use laravel::auth::RequestGuard;
use laravel::container::singleton;
use laravel::context;
use laravel::model::update;
use laravel::prelude::*;

use crate::models::{AccessToken, OAuthToken, TokenKind, User};

/// Accepts only tokens issued to the iOS app: everything destructive or account-level sits behind it...
#[singleton]
pub struct DeviceTokens;

impl RequestGuard for DeviceTokens {
    type User = User;

    async fn user(&self, request: &Request) -> laravel::Result<Option<User>> {
        let Some(plaintext) = request.bearer_token() else {
            return Ok(None);
        };
        match AccessToken::find_by_plaintext(plaintext).await? {
            Some(token) if token.kind == TokenKind::Device => accept(token).await,
            _ => Ok(None),
        }
    }
}

/// Connected agents only: the MCP server is for them, and an export belongs to the agent that asked for it...
#[singleton]
pub struct Agents;

impl RequestGuard for Agents {
    type User = User;

    async fn user(&self, request: &Request) -> laravel::Result<Option<User>> {
        let Some(plaintext) = request.bearer_token() else {
            return Ok(None);
        };
        let hash = AccessToken::hash(plaintext);
        let Some(token) = OAuthToken::first_where(OAuthToken::access_hash.eq(hash)).await? else {
            return Ok(None);
        };
        if token.access_expires_at.is_past() {
            return Ok(None);
        }
        let Some(agent) = AccessToken::find(token.access_token_id).await? else {
            return Ok(None);
        };
        context::add_hidden("scope", &token.scope);
        accept(agent).await
    }
}

pub fn current_token_kind() -> Option<TokenKind> {
    context::get_hidden("token_kind")
}

/// The access token row the current request authenticated with.
pub fn current_token_id() -> Option<u64> {
    context::get_hidden("token_id")
}

/// What the person allowed the agent that sent the current request to do.
pub fn current_scope() -> String {
    context::get_hidden("scope").unwrap_or_default()
}

async fn accept(mut token: AccessToken) -> laravel::Result<Option<User>> {
    context::add_hidden("token_id", token.id);
    context::add_hidden("token_kind", token.kind);

    // One write per token per minute is plenty to show "last used" without a write on every request...
    let is_stale = token.last_used_at.is_none_or(|used| used.plus(1.minutes()).is_past());
    if is_stale {
        update!(token {
            last_used_at: laravel::now()
        })
        .await?;
    }

    User::find(token.user_id).await
}

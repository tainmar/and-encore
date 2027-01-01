//! A connected agent is an `AccessToken` row of kind `Agent`: its name, and what its exports hang on.
//! The tokens it holds come and go in `oauth_tokens`.

use laravel::db;
use laravel::model::create;
use laravel::prelude::*;
use laravel::time::Timestamp;
use serde::Serialize;

use crate::exports;
use crate::models::{AccessToken, OAuthToken, TokenKind, User};
use crate::oauth::OAuthError;
use crate::oauth::authorizations::Grant;

const ACCESS_MINUTES: i64 = 60;
/// Counted from the last use, so an agent used now and then stays connected.
const REFRESH_DAYS: i64 = 90;
/// A client that lost the answer to a refresh, or runs twice, may bring the old token again.
const REUSE_SECONDS: i64 = 60;
/// How long a used refresh token is remembered, to notice when a copy of it turns up.
const REMEMBER_USED_DAYS: i64 = 7;

#[derive(Serialize)]
pub struct IssuedTokens {
    pub access_token: String,
    pub token_type: &'static str,
    pub expires_in: i64,
    pub refresh_token: String,
    pub scope: String,
}

/// The person said yes and the client came back with the code: the agent is connected.
pub async fn connect(user: &User, grant: &Grant) -> laravel::Result<IssuedTokens> {
    let client = &grant.authorization.client;
    let scope = grant.authorization.scopes.join(" ");
    db::transaction(async |_| {
        let agent = AccessToken::connect_agent(user, &client.display_name()).await?;
        issue(&agent, &AccessToken::hash(&client.client_id), &scope).await
    })
    .await
}

pub async fn refresh(refresh_token: &str, client_id: &str) -> laravel::Result<Result<IssuedTokens, OAuthError>> {
    let gone = OAuthError::new("invalid_grant", "Sign in again: this refresh token is no longer valid.");
    let hash = AccessToken::hash(refresh_token);
    let Some(token) = OAuthToken::first_where(OAuthToken::refresh_hash.eq(hash)).await? else {
        return Ok(Err(gone));
    };
    if token.client_hash != AccessToken::hash(client_id) || token.refresh_expires_at.is_past() {
        return Ok(Err(gone));
    }
    let Some(agent) = AccessToken::find(token.access_token_id).await? else {
        return Ok(Err(gone));
    };

    let used_long_ago = |at: Timestamp| at.plus(REUSE_SECONDS.seconds()).is_past();
    if token.used_at.is_some_and(used_long_ago) {
        // Two parties hold the same token and one of them shouldn't. Nobody can tell which...
        tracing::warn!(
            access_token_id = agent.id,
            "a used refresh token came back; disconnecting the agent"
        );
        disconnect(agent).await?;
        return Ok(Err(gone));
    }

    let now = laravel::now().timestamp();
    let issued = db::transaction(async |_| {
        OAuthToken::query()
            .filter(OAuthToken::id.eq(token.id) & OAuthToken::used_at.is_null())
            .update()
            .used_at(Some(now))
            .await?;
        OAuthToken::query()
            .filter(
                OAuthToken::access_token_id.eq(agent.id)
                    & OAuthToken::used_at.lt(now.minus((REMEMBER_USED_DAYS * 24).hours())),
            )
            .delete()
            .await?;
        issue(&agent, &token.client_hash, &token.scope).await
    })
    .await?;
    Ok(Ok(issued))
}

async fn issue(agent: &AccessToken, client_hash: &str, scope: &str) -> laravel::Result<IssuedTokens> {
    let access_token = format!("aao_{}", laravel::str::random(40));
    let refresh_token = format!("aar_{}", laravel::str::random(40));
    let now = laravel::now().timestamp();
    create!(OAuthToken {
        access_token: agent,
        access_hash: AccessToken::hash(&access_token),
        refresh_hash: AccessToken::hash(&refresh_token),
        client_hash,
        scope,
        access_expires_at: now.plus(ACCESS_MINUTES.minutes()),
        refresh_expires_at: now.plus((REFRESH_DAYS * 24).hours()),
    })
    .await?;
    Ok(IssuedTokens {
        access_token,
        token_type: "Bearer",
        expires_in: ACCESS_MINUTES * 60,
        refresh_token,
        scope: scope.to_owned(),
    })
}

/// The agent stops working right now, even if erasing its exports takes a while or fails.
pub async fn disconnect(agent: AccessToken) -> laravel::Result<()> {
    OAuthToken::query()
        .filter(OAuthToken::access_token_id.eq(agent.id))
        .delete()
        .await?;
    exports::erase_all_of(&agent).await?;
    agent.delete().await?;
    Ok(())
}

/// Agents that can never come back leave the list. Runs hourly inside the web server (see `app.rs`).
pub async fn forget_lapsed() -> laravel::Result<()> {
    let now = laravel::now().timestamp();
    OAuthToken::query()
        .filter(OAuthToken::refresh_expires_at.lt(now))
        .delete()
        .await?;
    let lapsed = AccessToken::query()
        .filter(AccessToken::kind.eq(TokenKind::Agent))
        .doesnt_have(AccessToken::oauth_tokens)
        .limit(500)
        .get()
        .await?;
    for agent in lapsed {
        disconnect(agent).await?;
    }
    Ok(())
}

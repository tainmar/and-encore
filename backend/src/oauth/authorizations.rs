//! What is remembered between a client's request, the person's sign-in with Apple and their answer.
//! It all lives in the cache, for minutes.
//!
//! The browser that starts must be the one that finishes: its session holds the request's ID, and the
//! sign-in comes back as a ticket only that browser is given. Without both, someone could send a
//! person a link and have their answer land in someone else's Claude.

use laravel::cache;
use laravel::prelude::*;
use serde::{Deserialize, Serialize};

use crate::models::{AccessToken, User};
use crate::oauth::clients::Client;

const MINUTES_TO_SIGN_IN: i64 = 15;
const MINUTES_TO_USE_CODE: i64 = 2;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Authorization {
    pub client: Client,
    pub redirect_uri: String,
    pub state: Option<String>,
    pub scopes: Vec<String>,
    pub code_challenge: String,
    /// Comes back inside Apple's identity token, which ties that token to this request.
    pub nonce: String,
}

/// Someone who has signed in with Apple and has yet to answer.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Ticket {
    pub authorization_id: String,
    pub user_id: u64,
}

/// What a client exchanges for tokens, once.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Grant {
    pub authorization: Authorization,
    pub user_id: u64,
}

pub async fn begin(authorization: &Authorization) -> laravel::Result<String> {
    remember("request", authorization, MINUTES_TO_SIGN_IN).await
}

pub async fn find(id: &str) -> laravel::Result<Option<Authorization>> {
    cache::get(&key("request", id)).await
}

pub async fn signed_in(authorization_id: &str, user: &User) -> laravel::Result<String> {
    let ticket = Ticket {
        authorization_id: authorization_id.to_owned(),
        user_id: user.id,
    };
    remember("ticket", &ticket, MINUTES_TO_SIGN_IN).await
}

pub async fn ticket(ticket: &str) -> laravel::Result<Option<Ticket>> {
    cache::get(&key("ticket", ticket)).await
}

pub async fn close(authorization_id: &str, ticket: &str) -> laravel::Result<()> {
    cache::forget(&key("ticket", ticket)).await?;
    cache::forget(&key("request", authorization_id)).await?;
    Ok(())
}

pub async fn issue_code(authorization: Authorization, user_id: u64) -> laravel::Result<String> {
    remember("code", &Grant { authorization, user_id }, MINUTES_TO_USE_CODE).await
}

/// A code works once, even when two requests bring it at the same moment.
pub async fn redeem(code: &str) -> laravel::Result<Option<Grant>> {
    let Some(grant) = cache::get::<Grant>(&key("code", code)).await? else {
        return Ok(None);
    };
    let is_first = cache::add(&key("code-used", code), true, (MINUTES_TO_USE_CODE * 2).minutes()).await?;
    Ok(is_first.then_some(grant))
}

async fn remember<T: Serialize + Sync>(kind: &str, value: &T, minutes: i64) -> laravel::Result<String> {
    let secret = laravel::str::random(40);
    cache::put(&key(kind, &secret), value, minutes.minutes()).await?;
    Ok(secret)
}

/// Hashed, like every other secret: reading the cache table must not be enough to use one.
fn key(kind: &str, secret: &str) -> String {
    format!("oauth:{kind}:{}", AccessToken::hash(secret))
}

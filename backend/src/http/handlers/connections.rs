use laravel::http::NoContent;
use laravel::prelude::*;
use laravel::time::Timestamp;
use serde::Serialize;

use crate::models::{AccessToken, TokenKind, User};
use crate::oauth::tokens;

/// An agent the person let in, as the app lists it.
#[derive(Serialize)]
pub struct Connection {
    pub id: u64,
    pub name: String,
    pub last_used_at: Option<Timestamp>,
    pub created_at: Timestamp,
}

pub async fn index(Authenticated(user): Authenticated<User>) -> laravel::Result<Json<Vec<Connection>>> {
    let agents = user
        .access_tokens()
        .filter(AccessToken::kind.eq(TokenKind::Agent))
        .latest(AccessToken::created_at)
        .get()
        .await?;

    Ok(Json(
        agents
            .into_iter()
            .map(|agent| Connection {
                id: agent.id,
                name: agent.name,
                last_used_at: agent.last_used_at,
                created_at: agent.created_at,
            })
            .collect(),
    ))
}

pub async fn destroy(
    Authenticated(user): Authenticated<User>,
    access_token: AccessToken,
) -> laravel::Result<NoContent> {
    laravel::abort_if(
        access_token.user_id != user.id || access_token.kind != TokenKind::Agent,
        404,
    )?;
    tokens::disconnect(access_token).await?;

    Ok(NoContent)
}

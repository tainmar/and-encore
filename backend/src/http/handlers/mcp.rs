use laravel::axum::extract::Request;
use laravel::axum::response::Response;
use laravel::prelude::*;

use crate::http::guards::{current_scope, current_token_id};
use crate::mcp;
use crate::models::{AccessToken, User};

/// The MCP server: what an agent such as Claude connects to, once its person has signed in.
pub async fn store(Authenticated(user): Authenticated<User>, request: Request) -> laravel::Result<Response> {
    let id = current_token_id().or_abort(401)?;
    let connection = AccessToken::find_or_fail(id).await?;
    let scope = current_scope();
    Ok(mcp::serve(
        mcp::Agent {
            user,
            connection,
            scope,
        },
        request,
    )
    .await)
}

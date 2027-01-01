use laravel::http::middleware::Throttle;
use laravel::http::{Next, middleware};
use laravel::prelude::*;
use laravel::rate_limit::Limit;

use crate::http::guards::current_token_kind;
use crate::http::handlers::oauth_authorizations::challenge;
use crate::models::TokenKind;

/// Agents get a tighter, separate budget than the app so a runaway agent import can't lock the
/// owner out of their own phone. Counters are per user, so connecting more agents doesn't buy more quota...
#[middleware]
pub async fn throttle_tokens(request: Request, next: Next) -> laravel::Result<Response> {
    let app_config = laravel::config();
    let config = app_config.section::<crate::config::services::Limits>();

    match current_token_kind() {
        Some(TokenKind::Agent) => {
            Throttle::per_minute(config.agent_per_minute)
                .and(Limit::per_day(config.agent_per_day))
                .bucket("agent")
                .handle(request, next)
                .await
        }
        _ => {
            Throttle::per_minute(config.device_per_minute)
                .bucket("device")
                .handle(request, next)
                .await
        }
    }
}

/// A client that gets this answer opens the browser for the person to sign in.
#[middleware]
pub async fn invite_to_sign_in(request: Request, next: Next) -> Response {
    let response = next.run(request).await;
    if response.status() == StatusCode::UNAUTHORIZED {
        return response.with_header("www-authenticate", challenge());
    }
    response
}

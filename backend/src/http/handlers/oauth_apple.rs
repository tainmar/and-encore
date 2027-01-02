use laravel::prelude::*;

use super::oauth_authorizations::{answer, expired, problem};
use crate::models::User;
use crate::oauth::authorizations;
use crate::services::apple::AppleIdentity;

#[laravel::input]
#[validate(anyone)]
pub struct AppleAnswer {
    pub state: Option<String>,
    pub id_token: Option<String>,
    pub error: Option<String>,
}

/// Apple posts here from its own site, so the browser sends no session cookie. What comes back is a
/// ticket, and the next page checks that the browser holding it is the one that started.
pub async fn store(apple: Inject<AppleIdentity>, Valid(input): Valid<AppleAnswer>) -> laravel::Result<Response> {
    let id = input.state.unwrap_or_default();
    let Some(authorization) = authorizations::find(&id).await? else {
        return Ok(expired());
    };
    if let Some(error) = input.error {
        tracing::info!(error, "Sign in with Apple stopped while connecting an agent");
        return answer(
            &authorization.redirect_uri,
            authorization.state.as_deref(),
            "error",
            "access_denied",
        );
    }

    let claims = apple.verify_web(&input.id_token.unwrap_or_default()).await?;
    laravel::abort_if(claims.nonce.as_deref() != Some(authorization.nonce.as_str()), 401)?;

    // An account starts in the app, with its first clip. One made here would be empty...
    let Some(user) = User::first_where(User::apple_sub.eq(&claims.sub)).await? else {
        return Ok(problem(
            "There is no & encore account for this Apple Account yet. Sign in on your iPhone first, then connect your agent again.",
        ));
    };

    let ticket = authorizations::signed_in(&id, &user).await?;
    Ok(Redirect::to("/oauth/consent")
        .with_query([("ticket", ticket)])
        .with_status(303)
        .with_header("cache-control", "no-store")
        .with_header("referrer-policy", "no-referrer")
        .into_response())
}

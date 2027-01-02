use laravel::http::NoContent;
use laravel::prelude::*;

use crate::accounts;
use crate::models::User;

pub async fn show(Authenticated(user): Authenticated<User>) -> Json<User> {
    Json(user)
}

pub async fn destroy(Authenticated(user): Authenticated<User>) -> laravel::Result<NoContent> {
    accounts::delete(user).await?;

    Ok(NoContent)
}

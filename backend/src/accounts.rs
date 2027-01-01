//! Account deletion (App Store guideline 5.1.1(v), GDPR art. 17). The person, their sign-ins and
//! their rows go at once, in the request. Their files follow in the background: a bucket erases them
//! one by one, and Railway cuts a request off after 5 minutes. `account_erasures` remembers what is
//! left to erase, so a crash or a deploy only delays it.

use laravel::cache;
use laravel::db;
use laravel::model::create;
use laravel::prelude::*;
use laravel::storage;
use laravel::task;

use crate::models::{AccountErasure, User};

/// An upload that was on its way in when the account went can still leave a file behind, so the
/// folders are swept until no such upload can be running.
const SWEEP_FOR_HOURS: i64 = 1;

pub async fn delete(user: User) -> laravel::Result<()> {
    let erasure = db::transaction(async |_| {
        let erasure = create!(AccountErasure { user_id: user.id }).await?;
        user.delete().await?;
        Ok(erasure)
    })
    .await?;

    // Refused only while the server shuts down. The account is gone either way, and the tick below
    // picks the files up when the server is back...
    if let Err(error) = task::background(async move { erase_files(erasure.user_id).await }) {
        tracing::warn!(%error, "left a deleted account's files to the hourly run");
    }
    Ok(())
}

/// Runs hourly inside the web server (see `app.rs`). One replica at a time; the others skip.
pub async fn finish_erasures() -> laravel::Result<()> {
    cache::lock("erase-accounts", 50.minutes())?
        .get(async || finish_erasures_now().await)
        .await?;
    Ok(())
}

async fn finish_erasures_now() -> laravel::Result<()> {
    let settled = laravel::now().timestamp().minus(SWEEP_FOR_HOURS.hours());
    for erasure in AccountErasure::query().get().await? {
        // One account that can't be erased must not hold up the others: reported, and retried next time...
        if let Err(error) = finish(&erasure, erasure.created_at < settled).await {
            tracing::error!(%error, user_id = erasure.user_id, "could not erase a deleted account's files");
        }
    }
    Ok(())
}

async fn finish(erasure: &AccountErasure, is_settled: bool) -> laravel::Result<()> {
    erase_files(erasure.user_id).await?;
    if is_settled {
        AccountErasure::query()
            .filter(AccountErasure::id.eq(erasure.id))
            .delete()
            .await?;
    }
    Ok(())
}

async fn erase_files(user_id: u64) -> laravel::Result<()> {
    storage::delete_directory(&format!("exports/{user_id}")).await?;
    storage::delete_directory(&format!("users/{user_id}")).await
}

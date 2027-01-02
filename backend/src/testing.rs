use laravel::foundation::ApplicationBuilder;
use laravel::http::client::Attachment;
use laravel::prelude::*;

use crate::models::{AccessToken, OAuthToken, User};
use crate::oauth::authorizations::{Authorization, Grant};
use crate::oauth::clients::Client;
use crate::oauth::tokens;

/// Create a fresh application for tests, reading `.env.testing` or `.env` with the overrides below.
pub fn create() -> Application {
    configure().create()
}

pub fn configure() -> ApplicationBuilder {
    crate::configure()
        .for_testing(env!("CARGO_MANIFEST_DIR"))
        .with_envs([
            ("APP_ENV", "testing"),
            ("APP_DEBUG", "true"),
            ("BCRYPT_ROUNDS", "4"),
            ("BROADCAST_CONNECTION", "discard"),
            ("CACHE_STORE", "memory"),
            ("FEATURE_STORE", "memory"),
            ("INERTIA_SSR", "false"),
            ("MAIL_MAILER", "log"),
            ("OTEL_SDK_DISABLED", "true"),
            ("QUEUE_CONNECTION", "sync"),
            ("SEARCH_ENGINE", "database"),
            ("SESSION_DRIVER", "memory"),
            ("SMS_SENDER", "log"),
            ("WORKFLOW_STORE", "memory"),
        ])
        .refresh_database()
}

/// A real file from `tests/fixtures`, made with ffmpeg (see its README).
pub fn fixture(name: &str) -> Attachment {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/");
    let data = std::fs::read(format!("{path}{name}")).expect("a file in tests/fixtures");
    Attachment::from_data(data, name.to_owned())
}

/// An agent this person connected, and the access token it holds.
pub async fn connect_agent(user: &User, name: &str, scope: &str) -> laravel::Result<(AccessToken, String)> {
    let grant = Grant {
        user_id: user.id,
        authorization: Authorization {
            client: Client {
                client_id: "test".to_owned(),
                client_name: name.to_owned(),
                redirect_uris: Vec::new(),
            },
            redirect_uri: String::new(),
            state: None,
            scopes: scope.split(' ').map(str::to_owned).collect(),
            code_challenge: String::new(),
            nonce: String::new(),
        },
    };
    let issued = tokens::connect(user, &grant).await?;
    let hash = AccessToken::hash(&issued.access_token);
    let token = OAuthToken::first_where(OAuthToken::access_hash.eq(hash))
        .await?
        .or_abort(404)?;
    Ok((
        AccessToken::find_or_fail(token.access_token_id).await?,
        issued.access_token,
    ))
}

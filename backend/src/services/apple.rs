use std::collections::HashMap;
use std::sync::Mutex;

use jsonwebtoken::jwk::JwkSet;
use jsonwebtoken::{Algorithm, DecodingKey, Validation, decode, decode_header};
use laravel::cache;
use laravel::config::Section;
use laravel::container::singleton;
use laravel::errors::Status;
use laravel::http::client;
use laravel::prelude::*;
use serde::Deserialize;

use crate::config::services::Apple;

const ISSUER: &str = "https://appleid.apple.com";
const KEYS_URL: &str = "https://appleid.apple.com/auth/keys";

#[derive(Clone, Debug, Deserialize)]
pub struct AppleClaims {
    pub sub: String,
    pub email: Option<String>,
    /// Only on tokens from the website, which sends one.
    pub nonce: Option<String>,
}

#[derive(Debug, thiserror::Error, Status)]
#[error("The Apple identity token is invalid.")]
#[status(401)]
pub struct InvalidIdentityToken;

/// Verifies Sign in with Apple identity tokens against Apple's published signing keys...
pub struct AppleIdentity {
    audiences: Vec<String>,
    web_client_id: Option<String>,
    fakes: Option<Mutex<HashMap<String, AppleClaims>>>,
}

#[singleton]
async fn apple_identity(config: Section<Apple>) -> laravel::Result<AppleIdentity> {
    Ok(AppleIdentity {
        audiences: config.audiences.clone(),
        web_client_id: config.web_client_id.clone(),
        fakes: None,
    })
}

impl AppleIdentity {
    pub fn fake(tokens: impl IntoIterator<Item = (&'static str, AppleClaims)>) -> Self {
        let tokens = tokens.into_iter().map(|(t, c)| (t.to_owned(), c)).collect();

        AppleIdentity {
            audiences: Vec::new(),
            web_client_id: None,
            fakes: Some(Mutex::new(tokens)),
        }
    }

    /// A token the iOS app got.
    pub async fn verify(&self, identity_token: &str) -> laravel::Result<AppleClaims> {
        self.verify_for(&self.audiences, identity_token).await
    }

    /// A token from Sign in with Apple on the website. The two are never interchangeable.
    pub async fn verify_web(&self, identity_token: &str) -> laravel::Result<AppleClaims> {
        self.verify_for(self.web_client_id.as_slice(), identity_token).await
    }

    async fn verify_for(&self, audiences: &[String], identity_token: &str) -> laravel::Result<AppleClaims> {
        if let Some(fakes) = &self.fakes {
            let fakes = fakes.lock().expect("fake apple tokens poisoned");
            return fakes
                .get(identity_token)
                .cloned()
                .ok_or_else(|| InvalidIdentityToken.into());
        }

        let kid = decode_header(identity_token)
            .ok()
            .and_then(|header| header.kid)
            .ok_or(InvalidIdentityToken)?;
        let jwk = Self::signing_keys()
            .await?
            .find(&kid)
            .cloned()
            .ok_or(InvalidIdentityToken)?;
        let key = DecodingKey::from_jwk(&jwk).map_err(|_| InvalidIdentityToken)?;

        let mut validation = Validation::new(Algorithm::RS256);
        validation.set_issuer(&[ISSUER]);
        validation.set_audience(audiences);

        let data = decode::<AppleClaims>(identity_token, &key, &validation).map_err(|_| InvalidIdentityToken)?;

        Ok(data.claims)
    }

    async fn signing_keys() -> laravel::Result<JwkSet> {
        // Apple rotates keys rarely; caching for an hour keeps sign-in off Apple's critical path...
        let body: String = cache::remember("apple:jwks", 1.hours(), async || {
            Ok(client::get(KEYS_URL).ensure_successful().await?.text().into_owned())
        })
        .await?;

        serde_json::from_str(&body).map_err(|_| InvalidIdentityToken.into())
    }
}

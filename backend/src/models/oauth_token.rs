use laravel::model::{BelongsTo, model};
use laravel::time::Timestamp;

use crate::models::AccessToken;

/// One access token and the refresh token that replaces it. Several can be valid at once.
#[model(table = "oauth_tokens")]
pub struct OAuthToken {
    pub id: u64,
    /// The connected agent, not a secret: see `AccessToken`.
    pub access_token_id: u64,
    #[serde(skip)]
    pub access_hash: String,
    #[serde(skip)]
    pub refresh_hash: String,
    /// Only the client a refresh token was given to may use it.
    #[serde(skip)]
    pub client_hash: String,
    pub scope: String,
    pub access_expires_at: Timestamp,
    pub refresh_expires_at: Timestamp,
    /// When the refresh token was exchanged for a new one.
    pub used_at: Option<Timestamp>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,

    #[belongs_to]
    pub access_token: BelongsTo<AccessToken>,
}

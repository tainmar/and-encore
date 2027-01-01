//! What a person sees in the browser when they connect an agent: Sign in with Apple, then one page
//! that says who is asking and for what.

use laravel::config::Section;
use laravel::http::client::reqwest::Url;
use laravel::prelude::*;
use laravel::url;
use laravel::view::Html;

use super::app_links::escape;
use super::oauth_metadata;
use super::oauth_tokens::is_our_resource;
use crate::config::services::Apple;
use crate::models::User;
use crate::oauth::authorizations::{self, Authorization};
use crate::oauth::{self, ADD, clients};

const PAGE: &str = include_str!("../../../docs/connect.html");
const APPLE: &str = "https://appleid.apple.com/auth/authorize";

#[laravel::query]
pub struct AuthorizationRequest {
    pub response_type: Option<String>,
    pub client_id: Option<String>,
    pub redirect_uri: Option<String>,
    pub state: Option<String>,
    pub scope: Option<String>,
    pub code_challenge: Option<String>,
    pub code_challenge_method: Option<String>,
    pub resource: Option<String>,
}

/// Where a client sends the browser. Checks the request, then hands over to Apple.
pub async fn create(
    config: Section<Apple>,
    session: Session,
    Query(input): Query<AuthorizationRequest>,
) -> laravel::Result<Response> {
    // Until the client and its address are known to belong together, errors stay on this page: sending
    // them to an unchecked address would let anyone use this server to redirect people...
    let client = match input.client_id.as_deref() {
        Some(client_id) => clients::find(client_id).await?,
        None => None,
    };
    let (Some(client), Some(redirect_uri)) = (client, input.redirect_uri) else {
        return Ok(problem("This app didn't say who it is, so & encore can't connect it."));
    };
    if !client.allows_redirect_to(&redirect_uri) {
        return Ok(problem(
            "This app asked to be answered at an address it hasn't declared.",
        ));
    }

    let refuse = |code: &str| answer(&redirect_uri, input.state.as_deref(), "error", code);
    if input.response_type.as_deref() != Some("code") {
        return refuse("unsupported_response_type");
    }
    if input.code_challenge_method.as_deref() != Some("S256") {
        return refuse("invalid_request");
    }
    // 32 bytes of SHA-256 in base64url are always 43 characters...
    let Some(code_challenge) = input.code_challenge.clone().filter(|challenge| challenge.len() == 43) else {
        return refuse("invalid_request");
    };
    if input
        .resource
        .as_deref()
        .is_some_and(|resource| !is_our_resource(resource))
    {
        return refuse("invalid_target");
    }
    let Some(web_client_id) = &config.web_client_id else {
        tracing::error!("APPLE_WEB_CLIENT_ID is not set, so nobody can connect an agent");
        return refuse("temporarily_unavailable");
    };

    let authorization = Authorization {
        client,
        redirect_uri: redirect_uri.clone(),
        state: input.state.clone(),
        scopes: oauth::scopes(input.scope.as_deref()),
        code_challenge,
        nonce: laravel::str::random(40),
    };
    let id = authorizations::begin(&authorization).await?;
    session.put("connecting", &id);

    // `form_post` is the only way Apple returns an identity token to a web page...
    let apple = Url::parse_with_params(
        APPLE,
        [
            ("client_id", web_client_id.as_str()),
            ("redirect_uri", &url::to("/oauth/apple")),
            ("response_type", "code id_token"),
            ("response_mode", "form_post"),
            ("state", &id),
            ("nonce", &authorization.nonce),
        ],
    )?;
    Ok(Redirect::to(apple.as_str()).into_response())
}

#[laravel::query]
pub struct Consent {
    pub ticket: Option<String>,
}

pub async fn show(session: Session, Query(input): Query<Consent>) -> laravel::Result<Response> {
    let ticket = input.ticket.unwrap_or_default();
    let Some((_, authorization, user)) = pending(&session, &ticket).await? else {
        return Ok(expired());
    };

    let name = escape(&authorization.client.display_name());
    let account = match (user.name.as_str(), user.email.as_deref()) {
        ("", None) => "your Apple Account".to_owned(),
        ("", Some(email)) => escape(email),
        (name, _) => escape(name),
    };
    let add = if authorization.scopes.iter().any(|scope| scope == ADD) {
        "<li>Create a track and add clips</li>"
    } else {
        ""
    };
    let destination = if clients::is_loopback(&authorization.redirect_uri) {
        "It runs on this computer. Continue only if you started this yourself a moment ago.".to_owned()
    } else {
        let host = Url::parse(&authorization.redirect_uri)
            .ok()
            .and_then(|url| url.host_str().map(str::to_owned))
            .unwrap_or_default();
        format!(
            "Your answer goes to <b>{}</b>. Continue only if you trust it.",
            escape(&host)
        )
    };

    Ok(page(
        &format!("Connect {name} to &amp; encore?"),
        &format!(
            r#"<p>You are signed in as {account}. {name} will be able to:</p>
<ul><li>See your tracks and clips</li>{add}<li>Ask for copies of clips on your phone, which you approve there each time</li></ul>
<p>It can't delete anything or change your settings. You can disconnect it at any time in the app, under Settings.</p>
<p class="note">{destination}</p>
<form method="post" action="/oauth/consent">
<input type="hidden" name="_token" value="{token}">
<input type="hidden" name="ticket" value="{ticket}">
<button name="answer" value="allow">Connect</button>
<button name="answer" value="deny" class="secondary">Cancel</button>
</form>"#,
            token = escape(&session.token()),
            ticket = escape(&ticket),
        ),
        200,
    ))
}

#[laravel::input]
#[validate(anyone)]
pub struct Answer {
    pub ticket: Option<String>,
    pub answer: Option<String>,
}

pub async fn store(session: Session, Valid(input): Valid<Answer>) -> laravel::Result<Response> {
    let ticket = input.ticket.unwrap_or_default();
    let Some((id, authorization, user)) = pending(&session, &ticket).await? else {
        return Ok(expired());
    };
    authorizations::close(&id, &ticket).await?;
    session.forget("connecting");

    let (redirect_uri, state) = (authorization.redirect_uri.clone(), authorization.state.clone());
    if input.answer.as_deref() != Some("allow") {
        return answer(&redirect_uri, state.as_deref(), "error", "access_denied");
    }
    let code = authorizations::issue_code(authorization, user.id).await?;
    answer(&redirect_uri, state.as_deref(), "code", &code)
}

/// The request this browser started and the person who signed in for it, if both still stand.
async fn pending(session: &Session, ticket: &str) -> laravel::Result<Option<(String, Authorization, User)>> {
    let Some(ticket) = authorizations::ticket(ticket).await? else {
        return Ok(None);
    };
    let started_here = session.get::<String>("connecting") == Some(ticket.authorization_id.clone());
    if !started_here {
        return Ok(None);
    }
    let Some(authorization) = authorizations::find(&ticket.authorization_id).await? else {
        return Ok(None);
    };
    let user = User::find(ticket.user_id).await?;
    Ok(user.map(|user| (ticket.authorization_id, authorization, user)))
}

/// Back to the client, with what it needs to check that the answer is ours and to its own question.
pub fn answer(redirect_uri: &str, state: Option<&str>, key: &str, value: &str) -> laravel::Result<Response> {
    let mut url = Url::parse(redirect_uri)?;
    {
        let mut query = url.query_pairs_mut();
        query.append_pair(key, value);
        if let Some(state) = state {
            query.append_pair("state", state);
        }
        query.append_pair("iss", &oauth::issuer());
    }
    Ok(Redirect::to(url.as_str())
        .with_header("cache-control", "no-store")
        .with_header("referrer-policy", "no-referrer")
        .into_response())
}

pub fn expired() -> Response {
    problem("This page has expired or was opened in another browser. Go back to your agent and connect again.")
}

pub fn problem(message: &str) -> Response {
    page(
        "&amp; encore can't connect",
        &format!("<p>{}</p>", escape(message)),
        400,
    )
}

/// Never inside another site's frame, where a click on Connect could be tricked out of someone.
fn page(title: &str, body: &str, status: u16) -> Response {
    Html::raw(PAGE.replace("{{title}}", title).replace("{{body}}", body))
        .with_status(status)
        .with_headers([
            ("cache-control", "no-store"),
            (
                "content-security-policy",
                "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'",
            ),
            ("x-frame-options", "DENY"),
            ("referrer-policy", "no-referrer"),
        ])
}

/// What a 401 from the MCP server says, so that the client knows where to send the person.
pub fn challenge() -> String {
    format!(
        r#"Bearer resource_metadata="{}", scope="{}""#,
        oauth_metadata::resource_url(),
        oauth::SCOPES.join(" ")
    )
}

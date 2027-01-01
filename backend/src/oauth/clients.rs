//! Who is asking. Nothing is stored about clients: one either publishes a metadata document and uses
//! its address as its ID, or registers and gets an ID that holds its own details, encrypted.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};

use laravel::cache;
use laravel::container::singleton;
use laravel::crypt;
use laravel::http::client::Client as Http;
use laravel::http::client::reqwest::Url;
use laravel::http::client::reqwest::dns::{Addrs, Name, Resolve, Resolving};
use laravel::http::client::reqwest::redirect::Policy;
use laravel::prelude::*;
use laravel::stream::TryStreamExt;
use serde::{Deserialize, Serialize};

use crate::models::AccessToken;

const MAX_DOCUMENT_BYTES: usize = 20_000;
const MAX_REDIRECT_URIS: usize = 10;
const MAX_URI_LENGTH: usize = 500;
const REGISTERED: &str = "reg_";

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Client {
    #[serde(default)]
    pub client_id: String,
    #[serde(default)]
    pub client_name: String,
    pub redirect_uris: Vec<String>,
}

impl Client {
    /// Apps on a computer listen on whatever port is free, so the port of a loopback address is ignored.
    pub fn allows_redirect_to(&self, uri: &str) -> bool {
        self.redirect_uris.iter().any(|allowed| {
            allowed == uri
                || match (loopback_without_port(allowed), loopback_without_port(uri)) {
                    (Some(allowed), Some(uri)) => allowed == uri,
                    _ => false,
                }
        })
    }

    pub fn display_name(&self) -> String {
        let name: String = self.client_name.chars().filter(|c| !c.is_control()).take(100).collect();
        let name = name.trim();
        if name.is_empty() {
            "An agent".to_owned()
        } else {
            name.to_owned()
        }
    }
}

pub fn is_loopback(uri: &str) -> bool {
    loopback_without_port(uri).is_some()
}

fn loopback_without_port(uri: &str) -> Option<Url> {
    let mut url = Url::parse(uri).ok()?;
    let is_loopback = url.scheme() == "http"
        && matches!(url.host_str(), Some("localhost" | "127.0.0.1" | "[::1]"))
        && url.username().is_empty()
        && url.password().is_none();
    if !is_loopback {
        return None;
    }
    url.set_port(None).ok()?;
    Some(url)
}

/// https, an app on the same computer, or an app's own scheme such as `cursor://`.
fn is_acceptable_redirect(uri: &str) -> bool {
    let Ok(url) = Url::parse(uri) else { return false };
    if uri.len() > MAX_URI_LENGTH || url.fragment().is_some() {
        return false;
    }
    match url.scheme() {
        "https" => url.host_str().is_some(),
        "http" => is_loopback(uri),
        "javascript" | "data" | "vbscript" | "file" | "blob" | "about" | "ftp" | "ws" | "wss" => false,
        _ => true,
    }
}

/// `None` when the redirect addresses can't be used.
pub fn register(name: Option<String>, redirect_uris: Vec<String>) -> laravel::Result<Option<Client>> {
    if redirect_uris.is_empty()
        || redirect_uris.len() > MAX_REDIRECT_URIS
        || !redirect_uris.iter().all(|uri| is_acceptable_redirect(uri))
    {
        return Ok(None);
    }
    let mut client = Client {
        client_id: String::new(),
        client_name: name.unwrap_or_default(),
        redirect_uris,
    };
    client.client_name = client.display_name();
    client.client_id = format!("{REGISTERED}{}", crypt::encrypt(&client)?);
    Ok(Some(client))
}

/// `None` when nobody we can identify goes by this ID.
pub async fn find(client_id: &str) -> laravel::Result<Option<Client>> {
    if let Some(details) = client_id.strip_prefix(REGISTERED) {
        return Ok(crypt::decrypt::<Client>(details).ok().map(|client| Client {
            client_id: client_id.to_owned(),
            ..client
        }));
    }
    let Some(url) = document_url(client_id) else {
        return Ok(None);
    };

    let key = format!("oauth:client:{}", AccessToken::hash(client_id));
    if let Some(client) = cache::get::<Client>(&key).await? {
        return Ok(Some(client));
    }
    let documents = laravel::resolve::<ClientDocuments>().await?;
    let client = match documents.fetch(url).await {
        Ok(client) => client,
        Err(error) => {
            tracing::warn!(%error, client_id, "could not read an OAuth client's metadata document");
            return Ok(None);
        }
    };
    if client.client_id != client_id
        || client.redirect_uris.is_empty()
        || !client.redirect_uris.iter().all(|uri| is_acceptable_redirect(uri))
    {
        return Ok(None);
    }
    cache::put(&key, &client, 1.hours()).await?;
    Ok(Some(client))
}

/// The ID comes from a stranger and this server is about to fetch it, so: https on its usual port, a
/// name and not an address, and nothing to log in with.
fn document_url(client_id: &str) -> Option<Url> {
    if client_id.len() > MAX_URI_LENGTH {
        return None;
    }
    let url = Url::parse(client_id).ok()?;
    let is_name = url.domain().is_some_and(|domain| domain.contains('.'));
    let is_plain = url.port().is_none()
        && url.username().is_empty()
        && url.password().is_none()
        && url.fragment().is_none()
        && url.path() != "/";
    (url.scheme() == "https" && is_name && is_plain).then_some(url)
}

/// Fetches metadata documents, and nothing on a private network: no redirects, and names that resolve
/// to an internal address are refused by the resolver the connection itself uses.
pub struct ClientDocuments {
    http: Http,
}

#[singleton]
async fn client_documents() -> laravel::Result<ClientDocuments> {
    Ok(ClientDocuments {
        http: Http::new()
            .timeout(5.seconds())
            .connect_timeout(3.seconds())
            .configure_transport(|transport| {
                transport
                    .redirect(Policy::none())
                    .no_proxy()
                    .dns_resolver(PublicAddresses)
            }),
    })
}

impl ClientDocuments {
    async fn fetch(&self, url: Url) -> laravel::Result<Client> {
        let read = async {
            let response = self.http.get(url.as_str()).ensure_successful().stream().await?;
            laravel::abort_if(response.status().as_u16() != 200, 400)?;
            let mut chunks = response.chunks();
            let mut body = Vec::new();
            while let Some(chunk) = chunks.try_next().await? {
                body.extend_from_slice(&chunk);
                if body.len() > MAX_DOCUMENT_BYTES {
                    return Err(laravel::Error::msg("the document is too large"));
                }
            }
            Ok(serde_json::from_slice(&body)?)
        };
        // Per-chunk timeouts alone would let a slow server hold the request open...
        tokio::time::timeout(std::time::Duration::from_secs(8), read).await?
    }
}

struct PublicAddresses;

impl Resolve for PublicAddresses {
    fn resolve(&self, name: Name) -> Resolving {
        Box::pin(async move {
            let addresses: Vec<SocketAddr> = tokio::net::lookup_host((name.as_str(), 0))
                .await?
                .filter(|address| is_public(address.ip()))
                .collect();
            if addresses.is_empty() {
                return Err("the name has no public address".into());
            }
            Ok(Box::new(addresses.into_iter()) as Addrs)
        })
    }
}

fn is_public(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => is_public_v4(ip),
        IpAddr::V6(ip) => is_public_v6(ip),
    }
}

fn is_public_v4(ip: Ipv4Addr) -> bool {
    let [a, b, c, _] = ip.octets();
    !(ip.is_private()
        || ip.is_loopback()
        || ip.is_link_local()
        || ip.is_documentation()
        || a == 0
        || a >= 224
        || (a == 100 && (64..128).contains(&b))
        || (a == 192 && b == 0 && c == 0)
        || (a == 198 && (b == 18 || b == 19)))
}

/// Only 2000::/3 is handed out for the public internet; 6to4, Teredo and documentation sit inside it.
fn is_public_v6(ip: Ipv6Addr) -> bool {
    let [first, second, ..] = ip.segments();
    first & 0xe000 == 0x2000 && first != 0x2002 && !(first == 0x2001 && (second == 0 || second == 0xdb8))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn client(redirect_uri: &str) -> Client {
        Client {
            client_id: "id".into(),
            client_name: "Claude".into(),
            redirect_uris: vec![redirect_uri.into()],
        }
    }

    #[test]
    fn only_loopback_addresses_may_change_port() {
        let code = client("http://localhost/callback");
        assert!(code.allows_redirect_to("http://localhost:3118/callback"));
        assert!(!code.allows_redirect_to("http://localhost:3118/other"));
        assert!(!code.allows_redirect_to("http://127.0.0.1:3118/callback"));
        assert!(!code.allows_redirect_to("http://localhost.evil.example/callback"));

        let web = client("https://claude.ai/api/mcp/auth_callback");
        assert!(web.allows_redirect_to("https://claude.ai/api/mcp/auth_callback"));
        assert!(!web.allows_redirect_to("https://claude.ai:8443/api/mcp/auth_callback"));
        assert!(!web.allows_redirect_to("https://claude.ai/api/mcp/auth_callback?next=evil"));
    }

    #[test]
    fn redirects_that_run_code_or_travel_in_the_clear_are_refused() {
        for bad in [
            "javascript:alert(1)",
            "data:text/html,x",
            "http://example.com/cb",
            "nonsense",
            "https://a.example/#x",
        ] {
            assert!(!is_acceptable_redirect(bad), "{bad}");
        }
        for good in [
            "https://a.example/cb",
            "http://127.0.0.1:1234/cb",
            "cursor://anysphere.cursor-mcp/oauth/callback",
        ] {
            assert!(is_acceptable_redirect(good), "{good}");
        }
    }

    #[test]
    fn metadata_is_only_fetched_from_public_names() {
        assert!(document_url("https://claude.ai/oauth/claude-code-client-metadata").is_some());
        for bad in [
            "http://claude.ai/x",
            "https://claude.ai/",
            "https://claude.ai:8443/x",
            "https://user@claude.ai/x",
            "https://127.0.0.1/x",
            "https://[::1]/x",
            "https://localhost/x",
        ] {
            assert!(document_url(bad).is_none(), "{bad}");
        }
        for private in [
            "10.0.0.1",
            "127.0.0.1",
            "169.254.169.254",
            "100.64.0.1",
            "0.0.0.0",
            "::1",
            "fd12::1",
            "fe80::1",
            "::ffff:10.0.0.1",
        ] {
            assert!(!is_public(private.parse().unwrap()), "{private}");
        }
        for public in ["160.79.104.10", "2607:6bc0::10"] {
            assert!(is_public(public.parse().unwrap()), "{public}");
        }
    }
}

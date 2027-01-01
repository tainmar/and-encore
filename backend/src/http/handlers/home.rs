use laravel::config::Section;
use laravel::url;
use laravel::view::Html;

use super::app_links::escape;
use crate::config::services::AppLinks;

const PAGE: &str = include_str!("../../../docs/home.html");

/// The website: what and-encore is, where to get it, and how to connect an agent. "Coming soon" turns
/// into a link once `APP_STORE_URL` is set.
pub async fn show(config: Section<AppLinks>) -> Html {
    let download = match &config.app_store_url {
        Some(url) => format!(
            r#"<a class="store" href="{}">Download on the App Store</a>"#,
            escape(url)
        ),
        None => r#"<span class="store">Coming soon to the App Store</span>"#.to_owned(),
    };

    Html::raw(
        PAGE.replace("{{download}}", &download)
            .replace("{{host}}", url::to("").trim_end_matches('/')),
    )
}

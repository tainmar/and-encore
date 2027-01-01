use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("oauth_tokens", |table| {
            table.id();
            // The connected agent. Disconnecting it ends its tokens...
            table.foreign_id("access_token_id").constrained().cascade_on_delete();
            table.string("access_hash").length(64).unique();
            table.string("refresh_hash").length(64).unique();
            table.string("client_hash").length(64);
            table.string("scope");
            table.timestamp("access_expires_at");
            table.timestamp("refresh_expires_at").index();
            table.timestamp("used_at").nullable();
            table.timestamps();

            table.index(["access_token_id"]);
        })
        .await
}

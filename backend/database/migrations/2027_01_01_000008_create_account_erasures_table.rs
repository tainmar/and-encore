use laravel::db::AnyTransaction;

/// Deleted accounts whose files are still being erased. Holds nothing about the person but the number
/// that names their folder, and the row goes once the folder is gone for good.
pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("account_erasures", |table| {
            table.id();
            // No foreign key: the user is already gone...
            table.big_integer("user_id");
            table.timestamps();
        })
        .await
}

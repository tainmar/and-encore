use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("export_clips", |table| {
            table.id();
            table.foreign_uuid("export_id").constrained().cascade_on_delete();
            table.foreign_uuid("clip_id").constrained().cascade_on_delete();
            // A temporary copy sent by the phone. Null when the server already has the clip...
            table.string("path").nullable();
            table.string("strip_path").nullable();
            table.big_integer("byte_size").nullable();
            // The phone could not find the clip either...
            table.boolean("is_missing").default(false);

            table.unique(["export_id", "clip_id"]);
            table.index(["clip_id"]);
        })
        .await
}

use laravel::db::AnyTransaction;

pub async fn migrate(tx: &mut AnyTransaction<'_>) -> laravel::Result<()> {
    tx.schema()
        .create("clips", |table| {
            table.uuid("id").primary();
            table.foreign_uuid("track_id").constrained().cascade_on_delete();
            table.date("filmed_on");
            table.timestamp("captured_at");
            table.string("source").length(16);
            // Who added it. Clips outlive their contributor: deleting an account only drops the credit...
            table.foreign_id("uploaded_by").nullable().references("users").null_on_delete();
            table.integer("duration_ms");
            table.integer("width");
            table.integer("height");
            table.string("blob_path").nullable();
            // Its beginning, middle and end side by side, as one JPEG: what an agent looks at...
            table.string("strip_path").nullable();
            table.string("content_type").length(64).nullable();
            table.big_integer("byte_size").nullable();
            table.string("device_ref").nullable();
            table.string("note").length(500).nullable();
            table.timestamps();
            table.timestamp("deleted_at").nullable().index();
            table.timestamp("files_purged_at").nullable();

            table.index(["track_id", "filmed_on", "captured_at", "id"]);
            // Account deletion nulls uploaded_by; without this it scans every clip...
            table.index(["uploaded_by"]);
        })
        .await
}

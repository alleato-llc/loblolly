use super::json;
use serde_json::Value;

/// A foreign key with no index on the columns that hold it. Deleting a row it
/// points to, or changing its key, then reads the whole table.
///
/// Names are spelled as SQL has to spell them.
#[derive(Clone, Debug, PartialEq)]
pub struct ForeignKey {
    pub name: String,
    pub table: String,
    pub columns: Vec<String>,
    /// The table it points to.
    pub references: String,
    /// Rows in the table that holds it, by the planner's estimate. None if nobody
    /// has counted.
    pub rows: Option<f64>,
}

impl ForeignKey {
    /// Reads the list the hosts have the server write, with the largest table first.
    pub fn list(text: &str) -> Vec<Self> {
        let parsed: Value = serde_json::from_str(text).unwrap_or_default();
        let items = parsed.as_array().into_iter().flatten();
        let mut keys: Vec<Self> = items
            .filter_map(Value::as_object)
            .filter_map(|object| {
                let columns = object.get("columns")?.as_array()?;
                Some(Self {
                    name: json::get_text(object, "name")?,
                    table: without_public(&json::get_text(object, "table")?),
                    columns: columns.iter().filter_map(json::text).collect(),
                    references: without_public(&json::get_text(object, "references")?),
                    rows: json::get_number(object, "rows").filter(|&rows| rows >= 0.0),
                })
            })
            .collect();
        let rows = |key: &Self| key.rows.unwrap_or(-1.0);
        keys.sort_by(|a, b| {
            rows(b)
                .total_cmp(&rows(a))
                .then_with(|| a.table.cmp(&b.table))
                .then_with(|| a.name.cmp(&b.name))
        });
        keys
    }

    pub fn index(&self) -> String {
        format!(
            "CREATE INDEX ON {} ({});",
            self.table,
            self.columns.join(", ")
        )
    }
}

/// As tables are named everywhere else.
fn without_public(table: &str) -> String {
    table.strip_prefix("public.").unwrap_or(table).into()
}

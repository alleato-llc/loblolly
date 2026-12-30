use crate::explain::text_cells;
use crate::{begin, ConnectionSettings, Error};
use loblolly_engine::ForeignKey;

/// Every foreign key whose columns no index starts with, as one cell of JSON.
///
/// Partial indexes do not count, since the check looks at every row, and a key that
/// a partition inherited is reported once, on the table it was declared on. The names
/// come out quoted where they have to be.
const UNINDEXED: &str = "\
SELECT coalesce(json_agg(json_build_object(
    'name', c.conname,
    'table', format('%I.%I', n.nspname, r.relname),
    'columns', (SELECT json_agg(quote_ident(a.attname) ORDER BY k.place)
                FROM unnest(c.conkey) WITH ORDINALITY AS k(attnum, place)
                JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = k.attnum),
    'references', format('%I.%I', fn.nspname, f.relname),
    'rows', r.reltuples)), '[]')::text
FROM pg_constraint c
JOIN pg_class r ON r.oid = c.conrelid
JOIN pg_namespace n ON n.oid = r.relnamespace
JOIN pg_class f ON f.oid = c.confrelid
JOIN pg_namespace fn ON fn.oid = f.relnamespace
WHERE c.contype = 'f' AND c.conparentid = 0
  AND NOT EXISTS (
    SELECT 1
    FROM pg_index i
    JOIN pg_class ic ON ic.oid = i.indexrelid
    JOIN pg_am am ON am.oid = ic.relam
    WHERE i.indrelid = c.conrelid AND i.indisvalid AND i.indpred IS NULL
      AND am.amname IN ('btree', 'hash')
      AND i.indnkeyatts >= cardinality(c.conkey)
      AND (i.indkey::int2[])[0:cardinality(c.conkey) - 1] @> c.conkey)";

/// The database's foreign keys with no index, the largest table first.
pub fn unindexed_foreign_keys(settings: &ConnectionSettings) -> Result<Vec<ForeignKey>, Error> {
    let mut client = begin(settings, "READ ONLY", |_| {})?;
    let statement = client
        .prepare(UNINDEXED)
        .map_err(|error| Error::running(&error, 0))?;
    let cells = text_cells(&mut client, &statement, 0)?;
    Ok(ForeignKey::list(&cells.join("\n")))
}

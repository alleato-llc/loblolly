#!/usr/bin/env python3
"""Capture, for every rule, a plan that has its problem and one that no longer does.

    scripts/capture_rules.py [rule ...]

Writes `fixtures/rules/<rule>.fires.json` and `<rule>.quiet.json`, which the tests of
both implementations read. The second plan is the first one's query after doing what
the finding advises, wherever that can be done.

Needs the container in docker/. It works in a database of its own, which it creates
and drops, so the one the other fixtures come from is not touched. Times vary from
run to run: run both test suites on what it writes.
"""

import argparse
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CONTAINER = "loblolly-db"
DATABASE = "loblolly_rule_capture"

# Vacuuming and analyzing are left out until a rule asks for them.
TABLES = """
CREATE TABLE item (id int, grp int, a int, b int, scattered int, pad text)
    WITH (autovacuum_enabled = off);
INSERT INTO item
    SELECT i, i % 1000, i % 100, i % 100, (hashint4(i) & 2147483647) % 200000, repeat('x', 100)
    FROM generate_series(1, 300000) i;
CREATE TABLE small (id int, v int) WITH (autovacuum_enabled = off);
INSERT INTO small SELECT i, i FROM generate_series(1, 1000) i;
CREATE TABLE lookup (id int, v int) WITH (autovacuum_enabled = off);
INSERT INTO lookup SELECT i, i FROM generate_series(1, 200000) i;
CREATE INDEX lookup_id ON lookup (id);
ANALYZE;
"""

SERIAL = "SET max_parallel_workers_per_gather = 0;"
ONLY_INDEXES = SERIAL + "SET enable_seqscan = off; SET enable_bitmapscan = off;"


def psql(sql, database=DATABASE):
    result = subprocess.run(
        ["docker", "exec", "-i", CONTAINER, "psql", "-U", "loblolly", "-d", database,
         "-qAt", "-v", "ON_ERROR_STOP=1"],
        input=sql, text=True, capture_output=True)
    if result.returncode:
        sys.exit(f"{result.stderr}\nin:\n{sql}")
    return result.stdout


def explain(query, settings=SERIAL, analyze=True):
    options = "ANALYZE, BUFFERS, " if analyze else ""
    output = psql(f"{settings}\nBEGIN;\n"
                  f"EXPLAIN ({options}VERBOSE, SETTINGS, FORMAT JSON) {query};\nROLLBACK;")
    # Statements in the settings may have printed something first.
    return output[output.index("[\n"):]


def no_analyze():
    query = "SELECT * FROM item WHERE id = 5"
    return explain(query, analyze=False), explain(query)


def hotspot():
    # Something always does most of the work, so this one has no remedy: the quiet
    # plan is one too short to talk about.
    return (explain("SELECT count(*) FROM item"),
            explain("SELECT count(*) FROM small WHERE id < 3"))


def row_misestimate():
    query = "SELECT * FROM item WHERE a = 1 AND b = 1"
    before = explain(query)
    psql("CREATE STATISTICS a_is_b (dependencies) ON a, b FROM item; ANALYZE item;")
    return before, explain(query)


def sequential_scan():
    query = "SELECT * FROM item WHERE id = 5"
    before = explain(query)
    psql("CREATE INDEX item_id ON item (id);")
    return before, explain(query)


def growing_scan():
    psql("""
        CREATE TABLE tenant (id int, name text) WITH (autovacuum_enabled = off);
        INSERT INTO tenant SELECT i, 'tenant ' || i FROM generate_series(1, 8000) i;
        ANALYZE tenant;
    """)
    query = "SELECT * FROM tenant WHERE id = 5"
    before = explain(query)
    # The statement the finding suggests.
    psql("CREATE INDEX ON tenant (id);")
    return before, explain(query)


def disk_sort():
    query = "SELECT * FROM item ORDER BY scattered"
    # 64MB is what the finding on the first asks for; the tests hold it to that.
    return (explain(query, SERIAL + "SET work_mem = '1MB';"),
            explain(query, SERIAL + "SET work_mem = '64MB';"))


def hash_spill():
    query = "SELECT count(x.pad) FROM item x JOIN item y ON x.id = y.id"
    settings = SERIAL + "SET enable_mergejoin = off; SET enable_nestloop = off;"
    return (explain(query, settings + "SET work_mem = '1MB';"),
            explain(query, settings + "SET work_mem = '256MB';"))


def temp_files():
    query = ("WITH c AS MATERIALIZED (SELECT id, pad FROM item) "
             "SELECT count(*) FROM c WHERE id > (SELECT min(id) FROM c)")
    return (explain(query, SERIAL + "SET work_mem = '1MB';"),
            explain(query, SERIAL + "SET work_mem = '256MB';"))


def heap_fetches():
    query = "SELECT id FROM lookup WHERE id < 50000"
    before = explain(query, ONLY_INDEXES)
    psql("VACUUM lookup;")
    return before, explain(query, ONLY_INDEXES)


def lossy_bitmap():
    psql("CREATE INDEX item_scattered ON item (scattered);")
    query = "SELECT count(pad) FROM item WHERE scattered BETWEEN 1000 AND 40000"
    settings = SERIAL + "SET enable_seqscan = off; SET enable_indexscan = off;"
    return (explain(query, settings + "SET work_mem = '64kB';"),
            explain(query, settings + "SET work_mem = '64MB';"))


def nested_loop_blowup():
    query = "SELECT sum(l.v) FROM item i JOIN lookup l ON l.id = i.scattered"
    return (explain(query, SERIAL + "SET enable_hashjoin = off; SET enable_mergejoin = off; "
                                    "SET enable_memoize = off;"),
            explain(query))


def filter_discard():
    psql("CREATE INDEX item_grp ON item (grp);")
    query = "SELECT * FROM item WHERE grp BETWEEN 1 AND 100 AND scattered = 77"
    before = explain(query, ONLY_INDEXES)
    psql("CREATE INDEX item_scattered_grp ON item (scattered, grp);")
    return before, explain(query, ONLY_INDEXES)


def join_filter_discard():
    query = "SELECT count(*) FROM item i JOIN small s ON i.a = s.id % 100 AND i.id {} s.v"
    return explain(query.format("<")), explain(query.format("="))


def parallel_shortfall():
    query = "SELECT count(*) FROM item"
    settings = ("SET max_parallel_workers_per_gather = 2; SET parallel_setup_cost = 0; "
                "SET parallel_tuple_cost = 0;")
    return (explain(query, settings + "SET max_parallel_workers = 0;"),
            explain(query, settings + "SET max_parallel_workers = 8;"))


def io_bound():
    # Emptying shared buffers is enough. The reads then come from the operating
    # system's cache, and are still most of what a bare count has to do.
    psql("""
        CREATE EXTENSION pg_buffercache;
        CHECKPOINT;
        SELECT count(pg_buffercache_evict(bufferid)) FROM pg_buffercache
        WHERE relfilenode = pg_relation_filenode('item')
          AND reldatabase = (SELECT oid FROM pg_database WHERE datname = current_database());
    """)
    query, settings = "SELECT count(*) FROM item", SERIAL + "SET track_io_timing = on;"
    return explain(query, settings), explain(query, settings)


def memoize_ineffective():
    # Statistics that say ten different keys, over a table that now has thousands.
    psql("""
        CREATE TABLE asker (id int, k int) WITH (autovacuum_enabled = off);
        INSERT INTO asker SELECT i, i % 10 FROM generate_series(1, 20000) i;
        ANALYZE asker;
        UPDATE asker SET k = (hashint4(id) & 2147483647) % 200000;
    """)
    query = "SELECT count(l.v) FROM asker a JOIN lookup l ON l.id = a.k"
    before = explain(query)
    # The side the keys come from, as the finding says.
    psql("ANALYZE asker;")
    return before, explain(query)


def planning_dominates():
    psql("CREATE UNIQUE INDEX small_id ON small (id); VACUUM ANALYZE small;")
    joins = "".join(f" JOIN small t{n} ON t{n}.id = t{n - 1}.id" for n in range(1, 12))
    # Most of the table, or it would run in no time, which is not worth a finding
    # however long it took to plan.
    query = f"SELECT count(*) FROM small t0{joins} WHERE t0.id >= "
    settings = "SET join_collapse_limit = 12; SET geqo = off;"
    prepared = (settings + "SET plan_cache_mode = force_generic_plan;"
                f"PREPARE chain (int) AS {query}$1; EXECUTE chain(1);")
    return explain(query + "1", settings), explain("EXECUTE chain(1)", prepared)


def trigger_overhead():
    psql("""
        CREATE TABLE parent (id int PRIMARY KEY);
        INSERT INTO parent SELECT generate_series(1, 2000);
        CREATE TABLE child (parent_id int REFERENCES parent);
        INSERT INTO child SELECT 1001 + i % 1000 FROM generate_series(1, 20000) i;
        ANALYZE parent; ANALYZE child;
    """)
    query = "DELETE FROM parent WHERE id <= 1000"
    # An index makes the check cheap but not free: it is still most of so short a
    # DELETE. The quiet plan is one with nothing to check.
    before = explain(query)
    psql("ALTER TABLE child DROP CONSTRAINT child_parent_id_fkey;")
    return before, explain(query)


def jit_overhead():
    query = "SELECT sum(id + a * b) FROM item WHERE id < 1000"
    return (explain(query, SERIAL + "SET jit = on; SET jit_above_cost = 0; "
                                    "SET jit_optimize_above_cost = 0;"),
            explain(query, SERIAL + "SET jit = off;"))


# By the names in docs/ARCHITECTURE.md.
RULES = {
    "hotspot": hotspot,
    "rowMisestimate": row_misestimate,
    "sequentialScan": sequential_scan,
    "growingScan": growing_scan,
    "diskSort": disk_sort,
    "hashSpill": hash_spill,
    "tempFiles": temp_files,
    "heapFetches": heap_fetches,
    "lossyBitmap": lossy_bitmap,
    "nestedLoopBlowup": nested_loop_blowup,
    "filterDiscard": filter_discard,
    "joinFilterDiscard": join_filter_discard,
    "parallelShortfall": parallel_shortfall,
    "ioBound": io_bound,
    "memoizeIneffective": memoize_ineffective,
    "planningDominates": planning_dominates,
    "triggerOverhead": trigger_overhead,
    "jitOverhead": jit_overhead,
    "noAnalyze": no_analyze,
}


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("rules", nargs="*", metavar="rule", help="only these")
    chosen = parser.parse_args().rules or list(RULES)
    unknown = [name for name in chosen if name not in RULES]
    if unknown:
        sys.exit(f"Not a rule: {', '.join(unknown)}")

    directory = ROOT / "fixtures/rules"
    directory.mkdir(parents=True, exist_ok=True)
    for name in chosen:
        # Fresh each time, so that no rule sees another's indexes. Fails, rather
        # than replaces, if there already is one by this name.
        psql(f"CREATE DATABASE {DATABASE}", "postgres")
        try:
            psql(TABLES)
            for state, plan in zip(("fires", "quiet"), RULES[name]()):
                json.loads(plan)
                (directory / f"{name}.{state}.json").write_text(plan)
        finally:
            psql(f"DROP DATABASE {DATABASE} WITH (FORCE)", "postgres")
        print(name)


if __name__ == "__main__":
    main()

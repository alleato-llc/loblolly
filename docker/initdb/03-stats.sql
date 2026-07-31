-- Post-seed statistics.
--
-- Note what is NOT analyzed: shop.reviews. It has autovacuum disabled and is
-- never analyzed here, so the planner falls back to default guesses on a
-- 250k-row table. Queries touching reviews therefore show dramatic
-- estimated-vs-actual row divergence, which is exactly what the analyzer's
-- misestimation diagnostic is meant to catch. Leave it alone.

SET search_path = shop, public;

VACUUM ANALYZE categories;
VACUUM ANALYZE suppliers;
VACUUM ANALYZE warehouses;
VACUUM ANALYZE products;
VACUUM ANALYZE inventory;
VACUUM ANALYZE customers;
VACUUM ANALYZE addresses;
VACUUM ANALYZE orders;
VACUUM ANALYZE order_items;
VACUUM ANALYZE payments;
VACUUM ANALYZE shipments;
VACUUM ANALYZE events;

-- reviews: intentionally left without statistics.
VACUUM (ANALYZE false) reviews;

-- A read-only role the app can connect as.
CREATE ROLE loblolly_ro LOGIN PASSWORD 'loblolly';
GRANT CONNECT ON DATABASE loblolly TO loblolly_ro;
GRANT USAGE ON SCHEMA shop, public TO loblolly_ro;
GRANT SELECT ON ALL TABLES IN SCHEMA shop TO loblolly_ro;
ALTER DEFAULT PRIVILEGES IN SCHEMA shop GRANT SELECT ON TABLES TO loblolly_ro;

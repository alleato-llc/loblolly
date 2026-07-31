-- Loblolly test database: a deliberately imperfect e-commerce schema.
--
-- The indexing here is intentionally incomplete. Several joins have no
-- supporting index, one table has statistics disabled, and one column has its
-- statistics target crushed to 1. Those are the conditions the analyzer is
-- supposed to make visible, so they are load-bearing -- do not "fix" them.

CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
CREATE EXTENSION IF NOT EXISTS pg_trgm;

CREATE SCHEMA shop;
SET search_path = shop, public;

-- ---------------------------------------------------------------- dimensions

CREATE TABLE categories (
    category_id integer PRIMARY KEY,
    parent_id   integer REFERENCES categories (category_id),
    name        text NOT NULL,
    slug        text NOT NULL UNIQUE,
    depth       integer NOT NULL
);

CREATE TABLE suppliers (
    supplier_id integer PRIMARY KEY,
    name        text NOT NULL,
    country     char(2) NOT NULL,
    rating      numeric(3, 2),
    active      boolean NOT NULL DEFAULT true
);

CREATE TABLE products (
    product_id   integer PRIMARY KEY,
    sku          text NOT NULL UNIQUE,
    name         text NOT NULL,
    category_id  integer NOT NULL REFERENCES categories (category_id),
    supplier_id  integer NOT NULL REFERENCES suppliers (supplier_id),
    price_cents  integer NOT NULL,
    weight_grams integer,
    attributes   jsonb,
    discontinued boolean NOT NULL DEFAULT false,
    created_at   timestamptz NOT NULL
);

CREATE TABLE warehouses (
    warehouse_id integer PRIMARY KEY,
    code         text NOT NULL UNIQUE,
    region       text NOT NULL
);

CREATE TABLE inventory (
    warehouse_id integer NOT NULL REFERENCES warehouses (warehouse_id),
    product_id   integer NOT NULL REFERENCES products (product_id),
    on_hand      integer NOT NULL,
    reserved     integer NOT NULL DEFAULT 0,
    reorder_at   integer NOT NULL DEFAULT 10,
    PRIMARY KEY (warehouse_id, product_id)
);

-- ------------------------------------------------------------------ customers

CREATE TABLE customers (
    customer_id  bigint PRIMARY KEY,
    email        text NOT NULL UNIQUE,
    full_name    text NOT NULL,
    country      char(2) NOT NULL,
    segment      text NOT NULL,
    loyalty_tier text,
    signup_date  date NOT NULL,
    last_seen_at timestamptz
);

CREATE TABLE addresses (
    address_id  bigint PRIMARY KEY,
    customer_id bigint NOT NULL REFERENCES customers (customer_id),
    kind        text NOT NULL,
    line1       text NOT NULL,
    city        text NOT NULL,
    region      text,
    postal_code text,
    country     char(2) NOT NULL
);

-- --------------------------------------------------------------------- orders

CREATE TABLE orders (
    order_id        bigint PRIMARY KEY,
    customer_id     bigint NOT NULL REFERENCES customers (customer_id),
    status          text NOT NULL,
    channel         text NOT NULL,
    placed_at       timestamptz NOT NULL,
    shipped_at      timestamptz,
    total_cents     bigint NOT NULL,
    discount_cents  integer NOT NULL DEFAULT 0,
    ship_address_id bigint REFERENCES addresses (address_id)
);

CREATE TABLE order_items (
    order_item_id    bigint PRIMARY KEY,
    order_id         bigint NOT NULL REFERENCES orders (order_id),
    product_id       integer NOT NULL REFERENCES products (product_id),
    quantity         integer NOT NULL,
    unit_price_cents integer NOT NULL,
    discount_cents   integer NOT NULL DEFAULT 0
);

CREATE TABLE payments (
    payment_id  bigint PRIMARY KEY,
    order_id    bigint NOT NULL REFERENCES orders (order_id),
    method      text NOT NULL,
    amount_cents bigint NOT NULL,
    captured_at timestamptz,
    status      text NOT NULL
);

CREATE TABLE shipments (
    shipment_id  bigint PRIMARY KEY,
    order_id     bigint NOT NULL REFERENCES orders (order_id),
    warehouse_id integer NOT NULL REFERENCES warehouses (warehouse_id),
    carrier      text NOT NULL,
    tracking     text,
    shipped_at   timestamptz,
    delivered_at timestamptz
);

CREATE TABLE reviews (
    review_id   bigint PRIMARY KEY,
    product_id  integer NOT NULL REFERENCES products (product_id),
    customer_id bigint NOT NULL REFERENCES customers (customer_id),
    rating      smallint NOT NULL,
    title       text,
    body        text,
    body_tsv    tsvector,
    details     jsonb,
    created_at  timestamptz NOT NULL
);

-- ------------------------------------------------------- partitioned events

CREATE TABLE events (
    event_id    bigint NOT NULL,
    customer_id bigint,
    session_id  uuid NOT NULL,
    kind        text NOT NULL,
    payload     jsonb,
    occurred_at timestamptz NOT NULL
) PARTITION BY RANGE (occurred_at);

DO $$
DECLARE
    start_month date := date '2025-01-01';
    m           date;
BEGIN
    FOR i IN 0..19 LOOP
        m := start_month + (i || ' months')::interval;
        EXECUTE format(
            'CREATE TABLE shop.events_%s PARTITION OF shop.events
               FOR VALUES FROM (%L) TO (%L)',
            to_char(m, 'YYYY_MM'), m, m + interval '1 month');
    END LOOP;
END $$;

-- ----------------------------------------------------------------- indexes
--
-- What is deliberately MISSING matters as much as what is here:
--   * order_items.product_id  -- no index: forces hash/seq joins on 1.2M rows
--   * orders.status/channel   -- no index: filters scan the whole table
--   * reviews.customer_id     -- no index: nested loops degrade badly
--   * products.supplier_id    -- no index
--   * events.customer_id      -- no index across 20 partitions

CREATE INDEX products_category_idx  ON products (category_id);
CREATE INDEX products_name_trgm_idx ON products USING gin (name gin_trgm_ops);
CREATE INDEX categories_parent_idx  ON categories (parent_id);

CREATE INDEX customers_country_idx  ON customers (country);
CREATE INDEX customers_signup_idx   ON customers (signup_date);
CREATE INDEX addresses_customer_idx ON addresses (customer_id);

CREATE INDEX orders_customer_idx    ON orders (customer_id);
CREATE INDEX orders_placed_at_idx   ON orders (placed_at);

CREATE INDEX order_items_order_idx  ON order_items (order_id);

CREATE INDEX payments_order_idx     ON payments (order_id);
CREATE INDEX shipments_order_idx    ON shipments (order_id);

CREATE INDEX reviews_product_idx    ON reviews (product_id);
CREATE INDEX reviews_body_tsv_idx   ON reviews USING gin (body_tsv);

CREATE INDEX events_occurred_idx    ON events (occurred_at);

-- ------------------------------------------------------ statistics sabotage

-- 'status' is heavily skewed AND has almost no histogram, so the planner's row
-- estimates for status predicates are wrong by an order of magnitude.
ALTER TABLE orders ALTER COLUMN status SET STATISTICS 1;

-- reviews never gets analyzed (see 03-stats.sql), so the planner works from
-- default guesses on a 250k-row table.
ALTER TABLE reviews SET (autovacuum_enabled = false);

-- ------------------------------------------------------------------- views

CREATE VIEW order_totals AS
SELECT o.order_id,
       o.customer_id,
       o.placed_at,
       o.status,
       sum(oi.quantity * oi.unit_price_cents - oi.discount_cents) AS computed_cents,
       count(*)                                                   AS line_count
FROM orders o
JOIN order_items oi ON oi.order_id = o.order_id
GROUP BY o.order_id, o.customer_id, o.placed_at, o.status;

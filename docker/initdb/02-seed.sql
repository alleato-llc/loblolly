-- Seed data for the Loblolly test database.
--
-- Sizes are chosen so the container seeds in well under a minute while still
-- being large enough that a bad plan is obviously bad: 1.2M order_items and
-- 1.5M events mean a missing index costs hundreds of milliseconds, not
-- microseconds. Distributions are deliberately skewed (a few customers place a
-- lot of orders, a few products sell constantly, 80% of orders are
-- 'delivered') because uniform data hides estimation errors.

SET search_path = shop, public;
SELECT setseed(0.4242);

-- ---------------------------------------------------------------- categories

INSERT INTO categories (category_id, parent_id, name, slug, depth)
SELECT 1, NULL, 'All', 'all', 0;

-- 12 top-level, then 2 levels of children beneath them.
INSERT INTO categories (category_id, parent_id, name, slug, depth)
SELECT g + 1, 1, 'Department ' || g, 'dept-' || g, 1
FROM generate_series(1, 12) g;

INSERT INTO categories (category_id, parent_id, name, slug, depth)
SELECT g + 13, 2 + (g % 12), 'Category ' || g, 'cat-' || g, 2
FROM generate_series(1, 60) g;

INSERT INTO categories (category_id, parent_id, name, slug, depth)
SELECT g + 73, 14 + (g % 60), 'Subcategory ' || g, 'sub-' || g, 3
FROM generate_series(1, 127) g;

-- ----------------------------------------------------------------- suppliers

INSERT INTO suppliers (supplier_id, name, country, rating, active)
SELECT g,
       'Supplier ' || g,
       (ARRAY['US','DE','CN','JP','GB','FR','IT','ES','CA','MX'])[1 + (g % 10)],
       round((2.5 + random() * 2.5)::numeric, 2),
       g % 17 <> 0
FROM generate_series(1, 500) g;

-- ---------------------------------------------------------------- warehouses

INSERT INTO warehouses (warehouse_id, code, region)
SELECT g,
       'WH-' || lpad(g::text, 3, '0'),
       (ARRAY['us-east','us-west','eu-central','apac'])[1 + (g % 4)]
FROM generate_series(1, 12) g;

-- ------------------------------------------------------------------ products

INSERT INTO products (product_id, sku, name, category_id, supplier_id,
                      price_cents, weight_grams, attributes, discontinued,
                      created_at)
SELECT g,
       'SKU-' || lpad(g::text, 7, '0'),
       (ARRAY['Aurora','Basalt','Cobalt','Dune','Ember','Fjord','Granite',
              'Harbor','Ionic','Juniper','Kestrel','Lumen'])[1 + (g % 12)]
         || ' ' ||
       (ARRAY['Jacket','Lamp','Chair','Bottle','Backpack','Monitor','Keyboard',
              'Speaker','Kettle','Rug','Mug','Desk'])[1 + ((g / 12) % 12)]
         || ' ' || (100 + (g % 900)),
       -- Category and supplier are correlated: without extended statistics the
       -- planner badly underestimates queries that filter on both.
       74 + (g % 127),
       1 + ((g % 127) * 3 + (g % 7)) % 500,
       500 + (random() * 49500)::int,
       (50 + random() * 5000)::int,
       jsonb_build_object(
           'color', (ARRAY['black','white','navy','olive','sand'])[1 + (g % 5)],
           'size',  (ARRAY['xs','s','m','l','xl'])[1 + ((g / 5) % 5)],
           'tags',  to_jsonb(ARRAY['tag' || (g % 23), 'tag' || (g % 41)])),
       g % 23 = 0,
       timestamptz '2023-01-01' + (random() * 900) * interval '1 day'
FROM generate_series(1, 20000) g;

-- ----------------------------------------------------------------- inventory

INSERT INTO inventory (warehouse_id, product_id, on_hand, reserved, reorder_at)
SELECT w.warehouse_id,
       p.product_id,
       (random() * 400)::int,
       (random() * 25)::int,
       10 + (p.product_id % 40)
FROM warehouses w
JOIN products p ON p.product_id % 4 = w.warehouse_id % 4;

-- ----------------------------------------------------------------- customers

INSERT INTO customers (customer_id, email, full_name, country, segment,
                       loyalty_tier, signup_date, last_seen_at)
SELECT g,
       'customer' || g || '@example.com',
       (ARRAY['Avery','Brook','Casey','Devon','Emery','Finley','Gray','Harper',
              'Indigo','Jordan','Kai','Logan'])[1 + (g % 12)]
         || ' ' ||
       (ARRAY['Nakamura','Okafor','Petrov','Quinn','Rossi','Silva','Tanaka',
              'Ueda','Vargas','Weber','Xu','Yilmaz'])[1 + ((g / 12) % 12)],
       (ARRAY['US','US','US','US','DE','GB','FR','JP','CA','BR'])[1 + (g % 10)],
       -- Heavily skewed: ~70% 'retail'.
       CASE WHEN g % 10 < 7 THEN 'retail'
            WHEN g % 10 < 9 THEN 'business'
            ELSE 'wholesale' END,
       CASE WHEN g % 4 = 0 THEN NULL
            ELSE (ARRAY['bronze','silver','gold','platinum'])[1 + (g % 4)] END,
       date '2021-01-01' + (random() * 1600)::int,
       timestamptz '2026-01-01' + (random() * 210) * interval '1 day'
FROM generate_series(1, 100000) g;

-- ----------------------------------------------------------------- addresses

INSERT INTO addresses (address_id, customer_id, kind, line1, city, region,
                       postal_code, country)
SELECT g,
       1 + (g % 100000),
       CASE WHEN g <= 100000 THEN 'shipping' ELSE 'billing' END,
       (100 + (g % 8900)) || ' ' ||
         (ARRAY['Oak','Maple','Cedar','Pine','Birch'])[1 + (g % 5)] || ' St',
       (ARRAY['Portland','Austin','Denver','Boston','Chicago','Seattle',
              'Atlanta','Phoenix'])[1 + (g % 8)],
       (ARRAY['OR','TX','CO','MA','IL','WA','GA','AZ'])[1 + (g % 8)],
       lpad(((g * 7919) % 99999)::text, 5, '0'),
       'US'
FROM generate_series(1, 140000) g;

-- -------------------------------------------------------------------- orders
--
-- customer_id follows a cubic power law, so a small set of customers accounts
-- for a large share of orders. Nested-loop plans that look fine on the average
-- customer fall apart on these.

INSERT INTO orders (order_id, customer_id, status, channel, placed_at,
                    shipped_at, total_cents, discount_cents, ship_address_id)
SELECT g,
       1 + floor(power(random(), 3) * 99999)::bigint,
       CASE
           WHEN r < 0.80 THEN 'delivered'
           WHEN r < 0.88 THEN 'shipped'
           WHEN r < 0.93 THEN 'processing'
           WHEN r < 0.97 THEN 'pending'
           WHEN r < 0.99 THEN 'cancelled'
           ELSE 'refunded'
       END,
       (ARRAY['web','web','web','mobile','mobile','partner'])[1 + (g % 6)],
       placed,
       CASE WHEN r < 0.88 THEN placed + (random() * 6) * interval '1 day' END,
       1000 + (random() * 90000)::bigint,
       CASE WHEN g % 9 = 0 THEN (random() * 3000)::int ELSE 0 END,
       1 + (g % 140000)
FROM (
    SELECT g,
           random() AS r,
           timestamptz '2025-01-01' + (random() * 575) * interval '1 day' AS placed
    FROM generate_series(1, 300000) g
) s;

-- --------------------------------------------------------------- order_items
--
-- 1..7 lines per order (order_id % 7), so ~1.2M rows. product_id is power-law
-- skewed toward low ids -- a handful of products appear in a large fraction of
-- all orders.

INSERT INTO order_items (order_item_id, order_id, product_id, quantity,
                         unit_price_cents, discount_cents)
SELECT row_number() OVER (),
       o.order_id,
       1 + floor(power(random(), 2) * 19999)::int,
       1 + (random() * 4)::int,
       500 + (random() * 49500)::int,
       CASE WHEN random() < 0.12 THEN (random() * 1500)::int ELSE 0 END
FROM orders o
CROSS JOIN LATERAL generate_series(1, 1 + (o.order_id % 7)) AS line;

-- ------------------------------------------------------------------ payments

INSERT INTO payments (payment_id, order_id, method, amount_cents, captured_at,
                      status)
SELECT o.order_id,
       o.order_id,
       (ARRAY['card','card','card','paypal','transfer','giftcard'])[1 + (o.order_id % 6)],
       o.total_cents,
       CASE WHEN o.status <> 'pending' THEN o.placed_at + interval '3 minutes' END,
       CASE WHEN o.status = 'pending'   THEN 'authorized'
            WHEN o.status = 'refunded'  THEN 'refunded'
            WHEN o.status = 'cancelled' THEN 'voided'
            ELSE 'captured' END
FROM orders o;

-- ----------------------------------------------------------------- shipments

INSERT INTO shipments (shipment_id, order_id, warehouse_id, carrier, tracking,
                       shipped_at, delivered_at)
SELECT o.order_id,
       o.order_id,
       1 + (o.order_id % 12),
       (ARRAY['ups','fedex','dhl','usps'])[1 + (o.order_id % 4)],
       'TRK' || lpad(o.order_id::text, 12, '0'),
       o.shipped_at,
       CASE WHEN o.status = 'delivered'
            THEN o.shipped_at + (1 + random() * 5) * interval '1 day' END
FROM orders o
WHERE o.shipped_at IS NOT NULL;

-- ------------------------------------------------------------------- reviews

INSERT INTO reviews (review_id, product_id, customer_id, rating, title, body,
                     body_tsv, details, created_at)
SELECT g,
       1 + floor(power(random(), 2) * 19999)::int,
       1 + floor(power(random(), 3) * 99999)::bigint,
       1 + (random() * 4)::int,
       (ARRAY['Great buy','Disappointed','Exactly as described','Would buy again',
              'Not for me','Solid value'])[1 + (g % 6)],
       body,
       to_tsvector('english', body),
       jsonb_build_object('verified', g % 3 = 0,
                          'helpful',  (random() * 50)::int),
       timestamptz '2025-01-01' + (random() * 575) * interval '1 day'
FROM (
    SELECT g,
           (ARRAY['The quality is excellent and shipping was fast.',
                  'Arrived damaged and support was slow to respond.',
                  'Works well enough for the price but feels cheap.',
                  'Perfect fit, exactly what the description promised.',
                  'Stopped working after two weeks of light use.',
                  'Comfortable, well made, and looks better in person.'])[1 + (g % 6)]
             AS body
    FROM generate_series(1, 250000) g
) s;

-- -------------------------------------------------------------------- events

INSERT INTO events (event_id, customer_id, session_id, kind, payload, occurred_at)
SELECT g,
       CASE WHEN g % 11 = 0 THEN NULL
            ELSE 1 + floor(power(random(), 3) * 99999)::bigint END,
       ('00000000-0000-4000-8000-' || lpad(((g / 9) % 1000000)::text, 12, '0'))::uuid,
       (ARRAY['page_view','page_view','page_view','add_to_cart','search',
              'checkout_start','purchase','logout'])[1 + (g % 8)],
       jsonb_build_object('path', '/p/' || (1 + (g % 20000)),
                          'ms',   (random() * 3000)::int),
       timestamptz '2025-01-01' + (random() * 605) * interval '1 day'
FROM generate_series(1, 1500000) g;

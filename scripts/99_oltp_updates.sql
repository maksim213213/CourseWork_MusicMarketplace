-- ============================================================================
-- 99_oltp_updates.sql  |  OPTIONAL demo of incremental load + SCD Type 2
-- Run this AFTER the first full pipeline, then re-run 04_etl_oltp_to_olap.sql.
-- It (a) relocates two customers  -> ETL creates new SCD2 versions
--    (b) adds a brand-new invoice -> ETL loads only the new fact rows.
-- ============================================================================
SET search_path = oltp;

-- (a) Two customers move to a new city / country (tracked SCD2 attributes)
UPDATE customer
SET city = 'Berlin', state = 'Berlin', country = 'Germany'
WHERE customer_id = (SELECT min(customer_id) FROM customer);

UPDATE customer
SET city = 'Toronto', state = 'Ontario', country = 'Canada'
WHERE customer_id = (SELECT min(customer_id)+1 FROM customer);

-- (b) A brand-new invoice for an existing customer, dated now
WITH c AS (SELECT customer_id, address, city, state, country, postal_code
           FROM customer ORDER BY customer_id LIMIT 1),
ins AS (
    INSERT INTO invoice(customer_id, invoice_date, billing_address, billing_city,
                        billing_state, billing_country, billing_postal_code, total)
    SELECT customer_id, date_trunc('second', CURRENT_TIMESTAMP),
           address, city, state, country, postal_code, 0
    FROM c
    ON CONFLICT (customer_id, invoice_date) DO NOTHING
    RETURNING invoice_id
)
INSERT INTO invoice_line(invoice_id, track_id, unit_price, quantity)
SELECT ins.invoice_id, t.track_id, t.unit_price, 1
FROM ins
JOIN track t ON t.track_id IN (SELECT track_id FROM track ORDER BY track_id LIMIT 3);

UPDATE invoice i
SET total = sub.s
FROM (SELECT invoice_id, SUM(unit_price*quantity) s FROM invoice_line GROUP BY invoice_id) sub
WHERE sub.invoice_id = i.invoice_id AND i.total IS DISTINCT FROM sub.s;

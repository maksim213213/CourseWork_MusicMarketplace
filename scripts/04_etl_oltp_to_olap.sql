-- ============================================================================
-- 04_etl_oltp_to_olap.sql  |  ETL : OLTP  -->  OLAP (snowflake DWH)
-- PostgreSQL 13+ | run after 01-02 (OLTP loaded) and 03 (OLAP schema created).
-- IDEMPOTENT: re-running loads only new data and only applies real changes.
-- Implements Slowly-Changing-Dimension Type 2 on dim_customer.
-- ============================================================================
SET search_path = olap, oltp, public;

-- ===== 1. dim_date : one row per calendar day in the invoice range ==========
INSERT INTO olap.dim_date(date_key, full_date, year, quarter, month, month_name,
                          day, day_of_week, day_name)
SELECT to_char(d,'YYYYMMDD')::int, d::date,
       EXTRACT(year FROM d)::int, EXTRACT(quarter FROM d)::int,
       EXTRACT(month FROM d)::int, trim(to_char(d,'Month')),
       EXTRACT(day FROM d)::int, EXTRACT(isodow FROM d)::int, trim(to_char(d,'Day'))
FROM generate_series(
        (SELECT min(invoice_date)::date FROM oltp.invoice),
        (SELECT max(invoice_date)::date FROM oltp.invoice),
        interval '1 day') AS g(d)
WHERE NOT EXISTS (SELECT 1 FROM olap.dim_date dd WHERE dd.full_date = d::date);

-- ===== 2. Catalog dimensions (snowflaked) ===================================
INSERT INTO olap.dim_artist(artist_bk, artist_name)
SELECT a.name, a.name FROM oltp.artist a
WHERE NOT EXISTS (SELECT 1 FROM olap.dim_artist d WHERE d.artist_bk = a.name);

INSERT INTO olap.dim_genre(genre_name)
SELECT g.name FROM oltp.genre g
WHERE NOT EXISTS (SELECT 1 FROM olap.dim_genre d WHERE d.genre_name = g.name);

INSERT INTO olap.dim_media_type(media_type_name)
SELECT m.name FROM oltp.media_type m
WHERE NOT EXISTS (SELECT 1 FROM olap.dim_media_type d WHERE d.media_type_name = m.name);

INSERT INTO olap.dim_album(album_title, artist_key)
SELECT al.title, da.artist_key
FROM oltp.album al
JOIN oltp.artist ar    ON ar.artist_id = al.artist_id
JOIN olap.dim_artist da ON da.artist_bk = ar.name
WHERE NOT EXISTS (SELECT 1 FROM olap.dim_album d
                  WHERE d.album_title = al.title AND d.artist_key = da.artist_key);

INSERT INTO olap.dim_track(track_name, album_key, genre_key, media_type_key, unit_price)
SELECT tr.name, dal.album_key, dg.genre_key, dmt.media_type_key, tr.unit_price
FROM oltp.track tr
JOIN oltp.album al      ON al.album_id  = tr.album_id
JOIN oltp.artist ar     ON ar.artist_id = al.artist_id
JOIN olap.dim_artist da ON da.artist_bk = ar.name
JOIN olap.dim_album dal ON dal.album_title = al.title AND dal.artist_key = da.artist_key
JOIN oltp.media_type mt ON mt.media_type_id = tr.media_type_id
JOIN olap.dim_media_type dmt ON dmt.media_type_name = mt.name
LEFT JOIN oltp.genre gr  ON gr.genre_id = tr.genre_id
LEFT JOIN olap.dim_genre dg ON dg.genre_name = gr.name
WHERE NOT EXISTS (SELECT 1 FROM olap.dim_track d
                  WHERE d.track_name = tr.name AND d.album_key = dal.album_key);

-- ===== 3. dim_employee (with manager name) ==================================
INSERT INTO olap.dim_employee(employee_bk, full_name, title, manager_name)
SELECT e.email, e.first_name||' '||e.last_name, e.title,
       m.first_name||' '||m.last_name
FROM oltp.employee e
LEFT JOIN oltp.employee m ON m.employee_id = e.reports_to
WHERE NOT EXISTS (SELECT 1 FROM olap.dim_employee d WHERE d.employee_bk = e.email);

-- ===== 4. dim_customer : SLOWLY CHANGING DIMENSION TYPE 2 ===================
-- 4a. Close versions whose tracked attributes changed in the source.
WITH src AS (
    SELECT c.email AS bk, c.city, c.state, c.country,
           e.first_name||' '||e.last_name AS support_rep
    FROM oltp.customer c
    LEFT JOIN oltp.employee e ON e.employee_id = c.support_rep_id
),
changed AS (
    SELECT d.customer_key
    FROM olap.dim_customer d
    JOIN src s ON s.bk = d.customer_bk
    WHERE d.is_current
      AND (d.city, d.state, d.country, d.support_rep)
          IS DISTINCT FROM (s.city, s.state, s.country, s.support_rep)
)
UPDATE olap.dim_customer d
SET is_current = FALSE, valid_to = CURRENT_TIMESTAMP
FROM changed ch
WHERE d.customer_key = ch.customer_key;

-- 4b. Insert a current version for every customer that has no current row
--     (covers brand-new customers AND the ones just closed in 4a).
INSERT INTO olap.dim_customer(customer_bk, first_name, last_name, city, state,
                              country, support_rep, valid_from, valid_to, is_current)
SELECT c.email, c.first_name, c.last_name, c.city, c.state, c.country,
       e.first_name||' '||e.last_name,
       COALESCE((SELECT max(valid_to) FROM olap.dim_customer d2
                 WHERE d2.customer_bk = c.email), TIMESTAMP '1900-01-01'),
       TIMESTAMP '9999-12-31', TRUE
FROM oltp.customer c
LEFT JOIN oltp.employee e ON e.employee_id = c.support_rep_id
WHERE NOT EXISTS (SELECT 1 FROM olap.dim_customer d
                  WHERE d.customer_bk = c.email AND d.is_current);

-- ===== 5. dim_playlist + bridge_playlist_track ==============================
INSERT INTO olap.dim_playlist(playlist_name)
SELECT p.name FROM oltp.playlist p
WHERE NOT EXISTS (SELECT 1 FROM olap.dim_playlist d WHERE d.playlist_name = p.name);

INSERT INTO olap.bridge_playlist_track(playlist_key, track_key)
SELECT dp.playlist_key, dt.track_key
FROM oltp.playlist_track pt
JOIN oltp.playlist p     ON p.playlist_id = pt.playlist_id
JOIN olap.dim_playlist dp ON dp.playlist_name = p.name
JOIN oltp.track tr       ON tr.track_id = pt.track_id
JOIN oltp.album al       ON al.album_id = tr.album_id
JOIN oltp.artist ar      ON ar.artist_id = al.artist_id
JOIN olap.dim_artist da  ON da.artist_bk = ar.name
JOIN olap.dim_album dal  ON dal.album_title = al.title AND dal.artist_key = da.artist_key
JOIN olap.dim_track dt   ON dt.track_name = tr.name AND dt.album_key = dal.album_key
WHERE NOT EXISTS (SELECT 1 FROM olap.bridge_playlist_track b
                  WHERE b.playlist_key = dp.playlist_key AND b.track_key = dt.track_key);

-- ===== 6. fact_sales (grain = invoice line) =================================
-- customer_key resolves to the SCD2 version valid at the invoice timestamp.
INSERT INTO olap.fact_sales(date_key, customer_key, track_key, employee_key,
                            src_invoice_id, src_track_id, quantity, unit_price, line_total)
SELECT to_char(i.invoice_date,'YYYYMMDD')::int,
       dc.customer_key, dt.track_key, de.employee_key,
       il.invoice_id, il.track_id, il.quantity, il.unit_price,
       il.unit_price * il.quantity
FROM oltp.invoice_line il
JOIN oltp.invoice  i  ON i.invoice_id = il.invoice_id
JOIN oltp.customer c  ON c.customer_id = i.customer_id
JOIN olap.dim_customer dc ON dc.customer_bk = c.email
     AND i.invoice_date >= dc.valid_from AND i.invoice_date < dc.valid_to
JOIN oltp.track tr    ON tr.track_id = il.track_id
JOIN oltp.album al    ON al.album_id = tr.album_id
JOIN oltp.artist ar   ON ar.artist_id = al.artist_id
JOIN olap.dim_artist da  ON da.artist_bk = ar.name
JOIN olap.dim_album dal  ON dal.album_title = al.title AND dal.artist_key = da.artist_key
JOIN olap.dim_track dt   ON dt.track_name = tr.name AND dt.album_key = dal.album_key
LEFT JOIN oltp.employee e ON e.employee_id = c.support_rep_id
LEFT JOIN olap.dim_employee de ON de.employee_bk = e.email
WHERE NOT EXISTS (SELECT 1 FROM olap.fact_sales f
                  WHERE f.src_invoice_id = il.invoice_id
                    AND f.src_track_id   = il.track_id);

-- ===== 7. fact_genre_monthly (AGGREGATE fact, recomputed each run) ==========
INSERT INTO olap.fact_genre_monthly(year, month, genre_key, tracks_sold,
                                    revenue, distinct_customers)
SELECT dd.year, dd.month, dt.genre_key,
       SUM(f.quantity), SUM(f.line_total), COUNT(DISTINCT f.customer_key)
FROM olap.fact_sales f
JOIN olap.dim_date  dd ON dd.date_key = f.date_key
JOIN olap.dim_track dt ON dt.track_key = f.track_key
WHERE dt.genre_key IS NOT NULL
GROUP BY dd.year, dd.month, dt.genre_key
ON CONFLICT (year, month, genre_key) DO UPDATE
  SET tracks_sold        = EXCLUDED.tracks_sold,
      revenue            = EXCLUDED.revenue,
      distinct_customers = EXCLUDED.distinct_customers;

-- ===== 8. ETL summary =======================================================
SELECT 'dim_date' t, count(*) n FROM olap.dim_date
UNION ALL SELECT 'dim_customer (all versions)', count(*) FROM olap.dim_customer
UNION ALL SELECT 'dim_customer (current)', count(*) FROM olap.dim_customer WHERE is_current
UNION ALL SELECT 'dim_track', count(*) FROM olap.dim_track
UNION ALL SELECT 'bridge_playlist_track', count(*) FROM olap.bridge_playlist_track
UNION ALL SELECT 'fact_sales', count(*) FROM olap.fact_sales
UNION ALL SELECT 'fact_genre_monthly', count(*) FROM olap.fact_genre_monthly
ORDER BY 1;

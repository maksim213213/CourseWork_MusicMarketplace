-- Snapshot synchronization: source IDs identify entities, labels may change.
-- Run 01 on the source and 03 on the warehouse before this script.
-- Catalog/staff: SCD1. Customers: source-journal SCD2. Sales: corrected in place.
-- Deleted sales/playlist links are removed; unused dimensions are retained.
\set ON_ERROR_STOP on
BEGIN ISOLATION LEVEL REPEATABLE READ;
SET LOCAL search_path = olap, public;
DO $$ BEGIN
    IF NOT pg_try_advisory_xact_lock(74201, 4) THEN
        RAISE EXCEPTION 'Another Music Marketplace ETL is running; retry after it finishes';
    END IF;
    IF to_regclass('etl_source.customer_history') IS NULL THEN
        RAISE EXCEPTION 'Run scripts/01_oltp_schema.sql on OLTP first';
    END IF;
END $$;

-- Fail instead of silently skipping customers if tracking has been bypassed.
DO $$ BEGIN
    IF EXISTS (
        SELECT 1 FROM oltp.customer c
        LEFT JOIN LATERAL (
            SELECT * FROM etl_source.customer_history h
            WHERE h.customer_id = c.customer_id ORDER BY effective_at DESC LIMIT 1
        ) h ON true
        WHERE h.history_id IS NULL OR
          (c.email,c.first_name,c.last_name,c.city,c.state,c.country,c.support_rep_id)
          IS DISTINCT FROM
          (h.email,h.first_name,h.last_name,h.city,h.state,h.country,h.support_rep_id)
    ) THEN
        RAISE EXCEPTION 'Customer journal does not match OLTP; check the source trigger';
    END IF;
END $$;

-- 1. Date dimension.
INSERT INTO dim_date(date_key, full_date, year, quarter, month, month_name,
                     day, day_of_week, day_name)
SELECT to_char(d,'YYYYMMDD')::int, d::date,
       EXTRACT(year FROM d)::int, EXTRACT(quarter FROM d)::int,
       EXTRACT(month FROM d)::int, trim(to_char(d,'Month')),
       EXTRACT(day FROM d)::int, EXTRACT(isodow FROM d)::int, trim(to_char(d,'Day'))
FROM generate_series((SELECT min(invoice_date)::date FROM oltp.invoice),
                     (SELECT max(invoice_date)::date FROM oltp.invoice),
                     interval '1 day') AS g(d)
ON CONFLICT (date_key) DO NOTHING;

-- 2. SCD1 dimensions: preserve surrogate keys on rename/reclassification.
INSERT INTO dim_artist AS d(src_artist_id, artist_bk, artist_name)
SELECT artist_id, name, name FROM oltp.artist
ON CONFLICT (src_artist_id) DO UPDATE
SET artist_bk = EXCLUDED.artist_bk, artist_name = EXCLUDED.artist_name
WHERE (d.artist_bk,d.artist_name) IS DISTINCT FROM (EXCLUDED.artist_bk,EXCLUDED.artist_name);

INSERT INTO dim_genre AS d(src_genre_id, genre_name)
SELECT genre_id, name FROM oltp.genre
ON CONFLICT (src_genre_id) DO UPDATE SET genre_name = EXCLUDED.genre_name
WHERE d.genre_name IS DISTINCT FROM EXCLUDED.genre_name;

INSERT INTO dim_media_type AS d(src_media_type_id, media_type_name)
SELECT media_type_id, name FROM oltp.media_type
ON CONFLICT (src_media_type_id) DO UPDATE SET media_type_name = EXCLUDED.media_type_name
WHERE d.media_type_name IS DISTINCT FROM EXCLUDED.media_type_name;

INSERT INTO dim_album AS d(src_album_id, album_title, artist_key)
SELECT s.album_id, s.title, a.artist_key
FROM oltp.album s JOIN dim_artist a ON a.src_artist_id = s.artist_id
ON CONFLICT (src_album_id) DO UPDATE
SET album_title = EXCLUDED.album_title, artist_key = EXCLUDED.artist_key
WHERE (d.album_title,d.artist_key) IS DISTINCT FROM (EXCLUDED.album_title,EXCLUDED.artist_key);

INSERT INTO dim_track AS d(src_track_id, track_name, album_key, genre_key, media_type_key, unit_price)
SELECT s.track_id, s.name, a.album_key, g.genre_key, m.media_type_key, s.unit_price
FROM oltp.track s
JOIN dim_album a ON a.src_album_id = s.album_id
JOIN dim_media_type m ON m.src_media_type_id = s.media_type_id
LEFT JOIN dim_genre g ON g.src_genre_id = s.genre_id
ON CONFLICT (src_track_id) DO UPDATE
SET track_name = EXCLUDED.track_name, album_key = EXCLUDED.album_key,
    genre_key = EXCLUDED.genre_key, media_type_key = EXCLUDED.media_type_key,
    unit_price = EXCLUDED.unit_price
WHERE (d.track_name,d.album_key,d.genre_key,d.media_type_key,d.unit_price)
      IS DISTINCT FROM
      (EXCLUDED.track_name,EXCLUDED.album_key,EXCLUDED.genre_key,EXCLUDED.media_type_key,EXCLUDED.unit_price);

INSERT INTO dim_employee AS d(src_employee_id, employee_bk, full_name, title, manager_name)
SELECT s.employee_id, s.email, s.first_name || ' ' || s.last_name, s.title,
       m.first_name || ' ' || m.last_name
FROM oltp.employee s LEFT JOIN oltp.employee m ON m.employee_id = s.reports_to
ON CONFLICT (src_employee_id) DO UPDATE
SET employee_bk = EXCLUDED.employee_bk, full_name = EXCLUDED.full_name,
    title = EXCLUDED.title, manager_name = EXCLUDED.manager_name
WHERE (d.employee_bk,d.full_name,d.title,d.manager_name) IS DISTINCT FROM
      (EXCLUDED.employee_bk,EXCLUDED.full_name,EXCLUDED.title,EXCLUDED.manager_name);

-- 3. Replay ALL new customer changes in chronological order. A journal
-- baseline may attach to a legacy current version, preserving historical keys.
DO $$
DECLARE
    h RECORD;
    current_version olap.dim_customer%ROWTYPE;
    effective_time TIMESTAMP;
BEGIN
    FOR h IN
        SELECT s.* FROM etl_source.customer_history s
        WHERE NOT EXISTS (SELECT 1 FROM olap.dim_customer d WHERE d.src_history_id = s.history_id)
        ORDER BY s.customer_id, s.effective_at
    LOOP
        SELECT * INTO current_version FROM olap.dim_customer
        WHERE src_customer_id = h.customer_id AND is_current;
        IF FOUND AND h.effective_at = TIMESTAMP '1900-01-01' AND
           (current_version.customer_bk,current_version.first_name,current_version.last_name,
            current_version.city,current_version.state,current_version.country,current_version.support_rep)
           IS NOT DISTINCT FROM
           (h.email,h.first_name,h.last_name,h.city,h.state,h.country,h.support_rep) THEN
            UPDATE olap.dim_customer
            SET src_history_id = h.history_id, support_rep_src_id = h.support_rep_id
            WHERE customer_key = current_version.customer_key;
            CONTINUE;
        END IF;
        effective_time := h.effective_at;
        IF current_version.customer_key IS NOT NULL THEN
            -- Unknown pre-installation changes can only be dated to capture.
            IF effective_time = TIMESTAMP '1900-01-01' THEN
                effective_time := h.recorded_at;
            END IF;
            IF effective_time <= current_version.valid_from THEN
                RAISE EXCEPTION 'Non-increasing history for customer %', h.customer_id;
            END IF;
            UPDATE olap.dim_customer SET is_current = false, valid_to = effective_time
            WHERE customer_key = current_version.customer_key;
        END IF;
        INSERT INTO olap.dim_customer
            (src_customer_id,src_history_id,customer_bk,first_name,last_name,
             city,state,country,support_rep,support_rep_src_id,valid_from,valid_to,is_current)
        VALUES (h.customer_id,h.history_id,h.email,h.first_name,h.last_name,
                h.city,h.state,h.country,h.support_rep,h.support_rep_id,
                effective_time,TIMESTAMP '9999-12-31',true);
    END LOOP;
END $$;
DO $$ BEGIN
    IF EXISTS (
        SELECT 1 FROM dim_customer a JOIN dim_customer b
          ON a.src_customer_id = b.src_customer_id AND a.customer_key < b.customer_key
         AND a.valid_from < b.valid_to AND b.valid_from < a.valid_to
    ) THEN
        RAISE EXCEPTION 'Overlapping customer history intervals';
    END IF;
END $$;

-- 4. Playlist names and exact membership snapshot.
INSERT INTO dim_playlist AS d(src_playlist_id, playlist_name)
SELECT playlist_id, name FROM oltp.playlist
ON CONFLICT (src_playlist_id) DO UPDATE SET playlist_name = EXCLUDED.playlist_name
WHERE d.playlist_name IS DISTINCT FROM EXCLUDED.playlist_name;
CREATE TEMP TABLE source_bridge ON COMMIT DROP AS
SELECT p.playlist_key,t.track_key FROM oltp.playlist_track s
JOIN dim_playlist p ON p.src_playlist_id = s.playlist_id
JOIN dim_track t ON t.src_track_id = s.track_id;
INSERT INTO bridge_playlist_track SELECT * FROM source_bridge
ON CONFLICT (playlist_key,track_key) DO NOTHING;
DELETE FROM bridge_playlist_track b WHERE NOT EXISTS
    (SELECT 1 FROM source_bridge s WHERE (s.playlist_key,s.track_key) = (b.playlist_key,b.track_key));

-- 5. Resolve every line, including corrections and late arrivals. Employee
-- attribution comes from the same historical customer version.
CREATE TEMP TABLE source_sales ON COMMIT DROP AS
SELECT il.invoice_line_id AS src_invoice_line_id,
       to_char(i.invoice_date,'YYYYMMDD')::int AS date_key,
       c.customer_key,t.track_key,e.employee_key,
       il.invoice_id AS src_invoice_id,il.track_id AS src_track_id,
       il.quantity,il.unit_price,il.unit_price*il.quantity AS line_total
FROM oltp.invoice_line il JOIN oltp.invoice i ON i.invoice_id = il.invoice_id
JOIN dim_customer c ON c.src_customer_id = i.customer_id
     AND i.invoice_date >= c.valid_from AND i.invoice_date < c.valid_to
JOIN dim_track t ON t.src_track_id = il.track_id
LEFT JOIN dim_employee e ON e.src_employee_id = c.support_rep_src_id;
DO $$ BEGIN
    IF (SELECT count(*) FROM source_sales) <> (SELECT count(*) FROM oltp.invoice_line)
       OR EXISTS (SELECT 1 FROM source_sales GROUP BY src_invoice_line_id HAVING count(*) <> 1) THEN
        RAISE EXCEPTION 'ETL cannot resolve every invoice line exactly once; no changes committed';
    END IF;
END $$;
INSERT INTO fact_sales AS d
    (src_invoice_line_id,date_key,customer_key,track_key,employee_key,
     src_invoice_id,src_track_id,quantity,unit_price,line_total)
SELECT * FROM source_sales
ON CONFLICT (src_invoice_line_id) DO UPDATE SET
    date_key = EXCLUDED.date_key, customer_key = EXCLUDED.customer_key,
    track_key = EXCLUDED.track_key, employee_key = EXCLUDED.employee_key,
    src_invoice_id = EXCLUDED.src_invoice_id, src_track_id = EXCLUDED.src_track_id,
    quantity = EXCLUDED.quantity, unit_price = EXCLUDED.unit_price, line_total = EXCLUDED.line_total
WHERE (d.date_key,d.customer_key,d.track_key,d.employee_key,d.src_invoice_id,
       d.src_track_id,d.quantity,d.unit_price,d.line_total) IS DISTINCT FROM
      (EXCLUDED.date_key,EXCLUDED.customer_key,EXCLUDED.track_key,EXCLUDED.employee_key,
       EXCLUDED.src_invoice_id,EXCLUDED.src_track_id,EXCLUDED.quantity,EXCLUDED.unit_price,EXCLUDED.line_total);
DELETE FROM fact_sales f WHERE NOT EXISTS
    (SELECT 1 FROM source_sales s WHERE s.src_invoice_line_id = f.src_invoice_line_id);

-- 6. Correct aggregates and delete disappeared groups. Count people, not SCD
-- versions. Unchanged rows are not physically updated.
CREATE TEMP TABLE source_monthly ON COMMIT DROP AS
SELECT d.year,d.month,t.genre_key,SUM(f.quantity)::int AS tracks_sold,
       SUM(f.line_total) AS revenue,COUNT(DISTINCT c.src_customer_id)::int AS distinct_customers
FROM fact_sales f JOIN dim_date d ON d.date_key = f.date_key
JOIN dim_track t ON t.track_key = f.track_key
JOIN dim_customer c ON c.customer_key = f.customer_key
WHERE t.genre_key IS NOT NULL GROUP BY d.year,d.month,t.genre_key;
INSERT INTO fact_genre_monthly AS d SELECT * FROM source_monthly
ON CONFLICT (year,month,genre_key) DO UPDATE SET
    tracks_sold = EXCLUDED.tracks_sold, revenue = EXCLUDED.revenue,
    distinct_customers = EXCLUDED.distinct_customers
WHERE (d.tracks_sold,d.revenue,d.distinct_customers) IS DISTINCT FROM
      (EXCLUDED.tracks_sold,EXCLUDED.revenue,EXCLUDED.distinct_customers);
DELETE FROM fact_genre_monthly f WHERE NOT EXISTS
    (SELECT 1 FROM source_monthly s WHERE (s.year,s.month,s.genre_key) = (f.year,f.month,f.genre_key));
COMMIT;
SELECT 'dim_customer (all versions)' AS t,count(*) AS n FROM olap.dim_customer
UNION ALL SELECT 'dim_customer (current)',count(*) FROM olap.dim_customer WHERE is_current
UNION ALL SELECT 'dim_track',count(*) FROM olap.dim_track
UNION ALL SELECT 'bridge_playlist_track',count(*) FROM olap.bridge_playlist_track
UNION ALL SELECT 'fact_sales',count(*) FROM olap.fact_sales
UNION ALL SELECT 'fact_genre_monthly',count(*) FROM olap.fact_genre_monthly
ORDER BY 1;

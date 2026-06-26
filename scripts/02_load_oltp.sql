-- ============================================================================
-- 02_load_oltp.sql  |  Load CSV files into the OLTP database
-- Run with psql from the project root:   psql -f scripts/02_load_oltp.sql
-- IDEMPOTENT / RERUNNABLE: loads only NEW rows; never overwrites unchanged data.
-- Strategy: 1) load raw CSVs into text staging tables
--           2) INSERT ... ON CONFLICT DO NOTHING into normalized tables,
--              resolving natural keys to surrogate keys via lookups.
-- ============================================================================
SET search_path = oltp, public;

-- ---- 1. Staging (raw text, no constraints) --------------------------------
CREATE SCHEMA IF NOT EXISTS staging;

DROP TABLE IF EXISTS staging.catalog, staging.employees, staging.customers,
                     staging.sales, staging.playlists;

CREATE TABLE staging.catalog(
    track_name text, album_title text, artist_name text, genre text,
    media_type text, composer text, milliseconds text, bytes text, unit_price text);
CREATE TABLE staging.employees(
    email text, first_name text, last_name text, title text, manager_email text,
    birth_date text, hire_date text, address text, city text, state text,
    country text, postal_code text, phone text);
CREATE TABLE staging.customers(
    email text, first_name text, last_name text, company text, address text,
    city text, state text, country text, postal_code text, phone text,
    support_rep_email text);
CREATE TABLE staging.sales(
    customer_email text, invoice_date text, billing_address text, billing_city text,
    billing_state text, billing_country text, billing_postal_code text,
    track_name text, album_title text, artist_name text, unit_price text, quantity text);
CREATE TABLE staging.playlists(
    playlist_name text, track_name text, album_title text, artist_name text);

-- ---- 2. Bulk load CSVs (paths are relative to psql's working directory) ----
\copy staging.catalog   FROM 'data/catalog.csv'   WITH (FORMAT csv, HEADER true)
\copy staging.employees FROM 'data/employees.csv' WITH (FORMAT csv, HEADER true)
\copy staging.customers FROM 'data/customers.csv' WITH (FORMAT csv, HEADER true)
\copy staging.sales     FROM 'data/sales.csv'     WITH (FORMAT csv, HEADER true)
\copy staging.playlists FROM 'data/playlists.csv' WITH (FORMAT csv, HEADER true)

-- ---- 3. Load lookup tables -------------------------------------------------
INSERT INTO genre(name)
SELECT DISTINCT genre FROM staging.catalog WHERE COALESCE(genre,'') <> ''
ON CONFLICT (name) DO NOTHING;

INSERT INTO media_type(name)
SELECT DISTINCT media_type FROM staging.catalog WHERE COALESCE(media_type,'') <> ''
ON CONFLICT (name) DO NOTHING;

INSERT INTO artist(name)
SELECT DISTINCT artist_name FROM staging.catalog WHERE COALESCE(artist_name,'') <> ''
ON CONFLICT (name) DO NOTHING;

INSERT INTO album(title, artist_id)
SELECT DISTINCT c.album_title, a.artist_id
FROM staging.catalog c
JOIN artist a ON a.name = c.artist_name
ON CONFLICT (title, artist_id) DO NOTHING;

INSERT INTO track(name, album_id, media_type_id, genre_id, composer,
                  milliseconds, bytes, unit_price)
SELECT DISTINCT ON (al.album_id, c.track_name)
       c.track_name, al.album_id, mt.media_type_id, g.genre_id,
       NULLIF(c.composer,''), c.milliseconds::int, c.bytes::bigint, c.unit_price::numeric
FROM staging.catalog c
JOIN artist     ar ON ar.name  = c.artist_name
JOIN album      al ON al.title = c.album_title AND al.artist_id = ar.artist_id
JOIN media_type mt ON mt.name  = c.media_type
LEFT JOIN genre g  ON g.name   = c.genre
ON CONFLICT (name, album_id) DO NOTHING;

-- ---- 4. Employees (two-pass for self-referencing manager) ------------------
INSERT INTO employee(last_name, first_name, title, birth_date, hire_date,
                     address, city, state, country, postal_code, phone, email)
SELECT last_name, first_name, NULLIF(title,''), birth_date::date, hire_date::date,
       address, city, state, country, postal_code, phone, email
FROM staging.employees
ON CONFLICT (email) DO NOTHING;

UPDATE employee e
SET    reports_to = m.employee_id
FROM   staging.employees s
JOIN   employee m ON m.email = s.manager_email
WHERE  e.email = s.email
  AND  COALESCE(s.manager_email,'') <> ''
  AND  e.reports_to IS DISTINCT FROM m.employee_id;

-- ---- 5. Customers ----------------------------------------------------------
INSERT INTO customer(first_name, last_name, company, address, city, state,
                     country, postal_code, phone, email, support_rep_id)
SELECT s.first_name, s.last_name, NULLIF(s.company,''), s.address, s.city,
       NULLIF(s.state,''), s.country, s.postal_code, s.phone, s.email, e.employee_id
FROM staging.customers s
LEFT JOIN employee e ON e.email = s.support_rep_email
ON CONFLICT (email) DO NOTHING;

-- ---- 6. Invoices (one per customer_email + invoice_date) -------------------
INSERT INTO invoice(customer_id, invoice_date, billing_address, billing_city,
                    billing_state, billing_country, billing_postal_code, total)
SELECT c.customer_id, s.invoice_date::timestamp,
       MAX(s.billing_address), MAX(s.billing_city), MAX(NULLIF(s.billing_state,'')),
       MAX(s.billing_country), MAX(s.billing_postal_code),
       SUM(s.unit_price::numeric * s.quantity::int)
FROM staging.sales s
JOIN customer c ON c.email = s.customer_email
GROUP BY c.customer_id, s.invoice_date::timestamp
ON CONFLICT (customer_id, invoice_date) DO NOTHING;

-- ---- 7. Invoice lines ------------------------------------------------------
INSERT INTO invoice_line(invoice_id, track_id, unit_price, quantity)
SELECT i.invoice_id, t.track_id, s.unit_price::numeric, s.quantity::int
FROM staging.sales s
JOIN customer c ON c.email = s.customer_email
JOIN invoice  i ON i.customer_id = c.customer_id
               AND i.invoice_date = s.invoice_date::timestamp
JOIN artist  ar ON ar.name  = s.artist_name
JOIN album   al ON al.title = s.album_title AND al.artist_id = ar.artist_id
JOIN track    t ON t.name   = s.track_name  AND t.album_id  = al.album_id
ON CONFLICT (invoice_id, track_id) DO NOTHING;

-- keep invoice.total consistent (only updates rows that actually changed)
UPDATE invoice i
SET    total = sub.s
FROM  (SELECT invoice_id, SUM(unit_price*quantity) AS s
       FROM invoice_line GROUP BY invoice_id) sub
WHERE  sub.invoice_id = i.invoice_id
  AND  i.total IS DISTINCT FROM sub.s;

-- ---- 8. Playlists + bridge -------------------------------------------------
INSERT INTO playlist(name)
SELECT DISTINCT playlist_name FROM staging.playlists WHERE COALESCE(playlist_name,'')<>''
ON CONFLICT (name) DO NOTHING;

INSERT INTO playlist_track(playlist_id, track_id)
SELECT DISTINCT p.playlist_id, t.track_id
FROM staging.playlists s
JOIN playlist p ON p.name   = s.playlist_name
JOIN artist  ar ON ar.name  = s.artist_name
JOIN album   al ON al.title = s.album_title AND al.artist_id = ar.artist_id
JOIN track    t ON t.name   = s.track_name  AND t.album_id  = al.album_id
ON CONFLICT (playlist_id, track_id) DO NOTHING;

-- ---- 9. Load summary -------------------------------------------------------
SELECT 'genre' t, count(*) n FROM genre
UNION ALL SELECT 'media_type', count(*) FROM media_type
UNION ALL SELECT 'artist',  count(*) FROM artist
UNION ALL SELECT 'album',   count(*) FROM album
UNION ALL SELECT 'track',   count(*) FROM track
UNION ALL SELECT 'employee',count(*) FROM employee
UNION ALL SELECT 'customer',count(*) FROM customer
UNION ALL SELECT 'invoice', count(*) FROM invoice
UNION ALL SELECT 'invoice_line', count(*) FROM invoice_line
UNION ALL SELECT 'playlist',count(*) FROM playlist
UNION ALL SELECT 'playlist_track', count(*) FROM playlist_track
ORDER BY 1;

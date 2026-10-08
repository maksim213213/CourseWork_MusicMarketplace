-- ============================================================================
-- 03_olap_schema.sql  |  Analytical Data Warehouse (snowflake schema)
-- PostgreSQL 13+ | stored in schema "olap" in the separate DWH database.
-- Use python run.py setup to provision read-only OLTP access via postgres_fdw.
--
-- Contents required by the assignment:
--   * Snowflake model (dimensions normalized into sub-dimensions)
--   * 2 fact tables          : fact_sales (transaction grain),
--                              fact_genre_monthly (aggregate grain)
--   * 1 SCD Type 2 dimension : dim_customer (tracks customer relocations)
--   * 1 Bridge table         : bridge_playlist_track (playlist <-> track M:N)
--   * Aggregations not present in OLTP (fact_genre_monthly)
-- Rerunnable: CREATE ... IF NOT EXISTS.
-- ============================================================================
\set ON_ERROR_STOP on
BEGIN;
CREATE SCHEMA IF NOT EXISTS olap;
SET search_path = olap;

-- ===== Dimensions (snowflaked) =============================================

CREATE TABLE IF NOT EXISTS dim_date (
    date_key    INT  PRIMARY KEY,          -- yyyymmdd
    full_date   DATE NOT NULL UNIQUE,
    year        INT  NOT NULL,
    quarter     INT  NOT NULL,
    month       INT  NOT NULL,
    month_name  VARCHAR(12) NOT NULL,
    day         INT  NOT NULL,
    day_of_week INT  NOT NULL,
    day_name    VARCHAR(12) NOT NULL
);

CREATE TABLE IF NOT EXISTS dim_artist (
    artist_key  INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    artist_bk   VARCHAR(200) NOT NULL UNIQUE,    -- natural key (artist name)
    artist_name VARCHAR(200) NOT NULL
);

CREATE TABLE IF NOT EXISTS dim_genre (
    genre_key  INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    genre_name VARCHAR(120) NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS dim_media_type (
    media_type_key  INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    media_type_name VARCHAR(120) NOT NULL UNIQUE
);

-- snowflake: album normalizes to artist
CREATE TABLE IF NOT EXISTS dim_album (
    album_key   INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    album_title VARCHAR(300) NOT NULL,
    artist_key  INT NOT NULL REFERENCES dim_artist(artist_key),
    UNIQUE (album_title, artist_key)
);

-- snowflake: track normalizes to album, genre, media_type
CREATE TABLE IF NOT EXISTS dim_track (
    track_key      INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    track_name     VARCHAR(300) NOT NULL,
    album_key      INT NOT NULL REFERENCES dim_album(album_key),
    genre_key      INT REFERENCES dim_genre(genre_key),
    media_type_key INT NOT NULL REFERENCES dim_media_type(media_type_key),
    unit_price     NUMERIC(6,2) NOT NULL,
    UNIQUE (track_name, album_key)
);

CREATE TABLE IF NOT EXISTS dim_employee (
    employee_key INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    employee_bk  VARCHAR(150) NOT NULL UNIQUE,   -- natural key (email)
    full_name    VARCHAR(200) NOT NULL,
    title        VARCHAR(120),
    manager_name VARCHAR(200)
);

-- SCD TYPE 2 dimension : a new version is created when a customer's
-- location or support rep changes; old version is closed (is_current=false).
CREATE TABLE IF NOT EXISTS dim_customer (
    customer_key    INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_bk     VARCHAR(150) NOT NULL,        -- natural key (email)
    first_name      VARCHAR(100),
    last_name       VARCHAR(100),
    city            VARCHAR(100),
    state           VARCHAR(100),
    country         VARCHAR(100),
    support_rep     VARCHAR(200),
    valid_from      TIMESTAMP NOT NULL DEFAULT '1900-01-01',
    valid_to        TIMESTAMP NOT NULL DEFAULT '9999-12-31',
    is_current      BOOLEAN   NOT NULL DEFAULT TRUE
);
-- at most one current version per natural key
CREATE UNIQUE INDEX IF NOT EXISTS ux_dim_customer_current
    ON dim_customer(customer_bk) WHERE is_current;

CREATE TABLE IF NOT EXISTS dim_playlist (
    playlist_key  INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    playlist_name VARCHAR(200) NOT NULL UNIQUE
);

-- ===== Bridge table (resolves playlist <-> track many-to-many) =============
CREATE TABLE IF NOT EXISTS bridge_playlist_track (
    playlist_key INT NOT NULL REFERENCES dim_playlist(playlist_key),
    track_key    INT NOT NULL REFERENCES dim_track(track_key),
    PRIMARY KEY (playlist_key, track_key)
);

-- ===== Fact 1 : transactional sales (grain = one invoice line) =============
CREATE TABLE IF NOT EXISTS fact_sales (
    sales_key      INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    date_key       INT NOT NULL REFERENCES dim_date(date_key),
    customer_key   INT NOT NULL REFERENCES dim_customer(customer_key),
    track_key      INT NOT NULL REFERENCES dim_track(track_key),
    employee_key   INT          REFERENCES dim_employee(employee_key),
    -- degenerate dimensions carried for traceability & idempotent ETL
    src_invoice_id INT NOT NULL,
    src_track_id   INT NOT NULL,
    quantity       INT NOT NULL,
    unit_price     NUMERIC(6,2) NOT NULL,
    line_total     NUMERIC(12,2) NOT NULL,
    UNIQUE (src_invoice_id, src_track_id)
);

-- ===== Fact 2 : monthly revenue per genre (AGGREGATE, not in OLTP) ==========
CREATE TABLE IF NOT EXISTS fact_genre_monthly (
    year               INT NOT NULL,
    month              INT NOT NULL,
    genre_key          INT NOT NULL REFERENCES dim_genre(genre_key),
    tracks_sold        INT NOT NULL,
    revenue            NUMERIC(14,2) NOT NULL,
    distinct_customers INT NOT NULL,
    PRIMARY KEY (year, month, genre_key)
);

CREATE INDEX IF NOT EXISTS ix_fact_sales_date     ON fact_sales(date_key);
CREATE INDEX IF NOT EXISTS ix_fact_sales_customer ON fact_sales(customer_key);
CREATE INDEX IF NOT EXISTS ix_fact_sales_track    ON fact_sales(track_key);

-- Upgrade the original warehouse in place. Source IDs are stable even when
-- names/emails change. Existing surrogate keys (including Power BI FKs) stay.
ALTER TABLE dim_artist ADD COLUMN IF NOT EXISTS src_artist_id INT;
ALTER TABLE dim_genre ADD COLUMN IF NOT EXISTS src_genre_id INT;
ALTER TABLE dim_media_type ADD COLUMN IF NOT EXISTS src_media_type_id INT;
ALTER TABLE dim_album ADD COLUMN IF NOT EXISTS src_album_id INT;
ALTER TABLE dim_track ADD COLUMN IF NOT EXISTS src_track_id INT;
ALTER TABLE dim_employee ADD COLUMN IF NOT EXISTS src_employee_id INT;
ALTER TABLE dim_playlist ADD COLUMN IF NOT EXISTS src_playlist_id INT;
ALTER TABLE dim_customer ADD COLUMN IF NOT EXISTS src_customer_id INT;
ALTER TABLE dim_customer ADD COLUMN IF NOT EXISTS src_history_id BIGINT;
ALTER TABLE dim_customer ADD COLUMN IF NOT EXISTS support_rep_src_id INT;
ALTER TABLE fact_sales ADD COLUMN IF NOT EXISTS src_invoice_line_id INT;

UPDATE dim_artist d SET src_artist_id = s.artist_id
FROM oltp.artist s WHERE d.src_artist_id IS NULL AND d.artist_bk = s.name;
UPDATE dim_genre d SET src_genre_id = s.genre_id
FROM oltp.genre s WHERE d.src_genre_id IS NULL AND d.genre_name = s.name;
UPDATE dim_media_type d SET src_media_type_id = s.media_type_id
FROM oltp.media_type s WHERE d.src_media_type_id IS NULL AND d.media_type_name = s.name;
UPDATE dim_album d SET src_album_id = s.album_id
FROM oltp.album s JOIN dim_artist a ON a.src_artist_id = s.artist_id
WHERE d.src_album_id IS NULL AND d.album_title = s.title AND d.artist_key = a.artist_key;
UPDATE dim_track d SET src_track_id = s.track_id
FROM oltp.track s JOIN dim_album a ON a.src_album_id = s.album_id
WHERE d.src_track_id IS NULL AND d.track_name = s.name AND d.album_key = a.album_key;
UPDATE dim_employee d SET src_employee_id = s.employee_id
FROM oltp.employee s WHERE d.src_employee_id IS NULL AND d.employee_bk = s.email;
UPDATE dim_playlist d SET src_playlist_id = s.playlist_id
FROM oltp.playlist s WHERE d.src_playlist_id IS NULL AND d.playlist_name = s.name;
UPDATE dim_customer d SET src_customer_id = s.customer_id
FROM oltp.customer s WHERE d.src_customer_id IS NULL AND d.customer_bk = s.email;
UPDATE dim_customer d SET support_rep_src_id = s.employee_id
FROM oltp.employee s
WHERE d.src_history_id IS NULL AND d.support_rep_src_id IS NULL
  AND d.support_rep = s.first_name || ' ' || s.last_name
  AND 1 = (SELECT count(*) FROM oltp.employee e
           WHERE e.first_name || ' ' || e.last_name = d.support_rep);
UPDATE fact_sales d SET src_invoice_line_id = s.invoice_line_id
FROM oltp.invoice_line s WHERE d.src_invoice_line_id IS NULL
  AND d.src_invoice_id = s.invoice_id AND d.src_track_id = s.track_id;

-- Fail instead of guessing when a legacy row cannot be mapped. Install this
-- upgrade before renaming/deleting legacy source records, or map those IDs
-- explicitly from a backup. The transaction rolls back an incomplete upgrade.
ALTER TABLE dim_artist ALTER COLUMN src_artist_id SET NOT NULL;
ALTER TABLE dim_genre ALTER COLUMN src_genre_id SET NOT NULL;
ALTER TABLE dim_media_type ALTER COLUMN src_media_type_id SET NOT NULL;
ALTER TABLE dim_album ALTER COLUMN src_album_id SET NOT NULL;
ALTER TABLE dim_track ALTER COLUMN src_track_id SET NOT NULL;
ALTER TABLE dim_employee ALTER COLUMN src_employee_id SET NOT NULL;
ALTER TABLE dim_playlist ALTER COLUMN src_playlist_id SET NOT NULL;
ALTER TABLE dim_customer ALTER COLUMN src_customer_id SET NOT NULL;
ALTER TABLE fact_sales ALTER COLUMN src_invoice_line_id SET NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS ux_artist_source ON dim_artist(src_artist_id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_genre_source ON dim_genre(src_genre_id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_media_type_source ON dim_media_type(src_media_type_id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_album_source ON dim_album(src_album_id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_track_source ON dim_track(src_track_id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_employee_source ON dim_employee(src_employee_id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_playlist_source ON dim_playlist(src_playlist_id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_customer_history ON dim_customer(src_history_id);
CREATE UNIQUE INDEX IF NOT EXISTS ux_sales_source ON fact_sales(src_invoice_line_id);
DROP INDEX IF EXISTS ux_dim_customer_current;
CREATE UNIQUE INDEX IF NOT EXISTS ux_customer_source_current
    ON dim_customer(src_customer_id) WHERE is_current;
CREATE UNIQUE INDEX IF NOT EXISTS ux_customer_version_start
    ON dim_customer(src_customer_id, valid_from);

-- Descriptive labels may be reused after source deletion; identity is the
-- source ID, not a name. Legacy natural-key uniqueness is no longer needed.
ALTER TABLE dim_artist DROP CONSTRAINT IF EXISTS dim_artist_artist_bk_key;
ALTER TABLE dim_genre DROP CONSTRAINT IF EXISTS dim_genre_genre_name_key;
ALTER TABLE dim_media_type DROP CONSTRAINT IF EXISTS dim_media_type_media_type_name_key;
ALTER TABLE dim_album DROP CONSTRAINT IF EXISTS dim_album_album_title_artist_key_key;
ALTER TABLE dim_track DROP CONSTRAINT IF EXISTS dim_track_track_name_album_key_key;
ALTER TABLE dim_employee DROP CONSTRAINT IF EXISTS dim_employee_employee_bk_key;
ALTER TABLE dim_playlist DROP CONSTRAINT IF EXISTS dim_playlist_playlist_name_key;
ALTER TABLE fact_sales DROP CONSTRAINT IF EXISTS fact_sales_src_invoice_id_src_track_id_key;

DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint
                   WHERE conrelid = 'olap.dim_customer'::regclass
                     AND conname = 'ck_customer_interval') THEN
        ALTER TABLE dim_customer ADD CONSTRAINT ck_customer_interval
            CHECK (valid_from < valid_to AND
                   (is_current = (valid_to = TIMESTAMP '9999-12-31')));
    END IF;
END $$;
COMMIT;

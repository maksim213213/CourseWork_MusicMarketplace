-- ============================================================================
-- 03_olap_schema.sql  |  Analytical Data Warehouse (snowflake schema)
-- PostgreSQL 13+ | stored in schema "olap", logically separate from "oltp".
-- (To put it in a physically separate database, see README section
--  "Separate OLAP database via postgres_fdw".)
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

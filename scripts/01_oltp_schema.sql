-- ============================================================================
-- 01_oltp_schema.sql  |  Online Music Marketplace - OLTP (transactional) database
-- PostgreSQL 13+  |  3rd Normal Form  |  11 tables
-- Rerunnable: uses CREATE ... IF NOT EXISTS (does NOT drop existing data).
-- ============================================================================
CREATE SCHEMA IF NOT EXISTS oltp;
SET search_path = oltp;

-- ---- Reference / lookup tables --------------------------------------------
CREATE TABLE IF NOT EXISTS genre (
    genre_id   INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name       VARCHAR(120) NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS media_type (
    media_type_id INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name          VARCHAR(120) NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS artist (
    artist_id  INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name       VARCHAR(200) NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS album (
    album_id   INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    title      VARCHAR(300) NOT NULL,
    artist_id  INT NOT NULL REFERENCES artist(artist_id),
    UNIQUE (title, artist_id)
);

CREATE TABLE IF NOT EXISTS track (
    track_id      INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name          VARCHAR(300) NOT NULL,
    album_id      INT NOT NULL REFERENCES album(album_id),
    media_type_id INT NOT NULL REFERENCES media_type(media_type_id),
    genre_id      INT REFERENCES genre(genre_id),
    composer      VARCHAR(300),
    milliseconds  INT    NOT NULL CHECK (milliseconds > 0),
    bytes         BIGINT          CHECK (bytes >= 0),
    unit_price    NUMERIC(6,2) NOT NULL CHECK (unit_price >= 0),
    UNIQUE (name, album_id)
);

-- ---- People ----------------------------------------------------------------
CREATE TABLE IF NOT EXISTS employee (
    employee_id INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    last_name   VARCHAR(100) NOT NULL,
    first_name  VARCHAR(100) NOT NULL,
    title       VARCHAR(120),
    reports_to  INT REFERENCES employee(employee_id),   -- self-referencing hierarchy
    birth_date  DATE,
    hire_date   DATE,
    address     VARCHAR(200),
    city        VARCHAR(100),
    state       VARCHAR(100),
    country     VARCHAR(100),
    postal_code VARCHAR(20),
    phone       VARCHAR(40),
    email       VARCHAR(150) NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS customer (
    customer_id    INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    first_name     VARCHAR(100) NOT NULL,
    last_name      VARCHAR(100) NOT NULL,
    company        VARCHAR(200),
    address        VARCHAR(200),
    city           VARCHAR(100),
    state          VARCHAR(100),
    country        VARCHAR(100),
    postal_code    VARCHAR(20),
    phone          VARCHAR(40),
    email          VARCHAR(150) NOT NULL UNIQUE,
    support_rep_id INT REFERENCES employee(employee_id)
);

-- ---- Sales -----------------------------------------------------------------
CREATE TABLE IF NOT EXISTS invoice (
    invoice_id          INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id         INT NOT NULL REFERENCES customer(customer_id),
    invoice_date        TIMESTAMP NOT NULL,
    billing_address     VARCHAR(200),
    billing_city        VARCHAR(100),
    billing_state       VARCHAR(100),
    billing_country     VARCHAR(100),
    billing_postal_code VARCHAR(20),
    total               NUMERIC(12,2) NOT NULL DEFAULT 0,
    -- natural business key of an invoice = who + when
    UNIQUE (customer_id, invoice_date)
);

CREATE TABLE IF NOT EXISTS invoice_line (
    invoice_line_id INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    invoice_id INT NOT NULL REFERENCES invoice(invoice_id) ON DELETE CASCADE,
    track_id   INT NOT NULL REFERENCES track(track_id),
    unit_price NUMERIC(6,2) NOT NULL CHECK (unit_price >= 0),
    quantity   INT NOT NULL CHECK (quantity > 0),
    UNIQUE (invoice_id, track_id)
);

-- ---- Playlists (many-to-many with tracks) ----------------------------------
CREATE TABLE IF NOT EXISTS playlist (
    playlist_id INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name        VARCHAR(200) NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS playlist_track (
    playlist_id INT NOT NULL REFERENCES playlist(playlist_id) ON DELETE CASCADE,
    track_id    INT NOT NULL REFERENCES track(track_id)       ON DELETE CASCADE,
    PRIMARY KEY (playlist_id, track_id)
);

-- ---- Helpful indexes on foreign keys --------------------------------------
CREATE INDEX IF NOT EXISTS ix_album_artist     ON album(artist_id);
CREATE INDEX IF NOT EXISTS ix_track_album      ON track(album_id);
CREATE INDEX IF NOT EXISTS ix_track_genre      ON track(genre_id);
CREATE INDEX IF NOT EXISTS ix_track_mediatype  ON track(media_type_id);
CREATE INDEX IF NOT EXISTS ix_customer_rep     ON customer(support_rep_id);
CREATE INDEX IF NOT EXISTS ix_invoice_customer ON invoice(customer_id);
CREATE INDEX IF NOT EXISTS ix_invline_invoice  ON invoice_line(invoice_id);
CREATE INDEX IF NOT EXISTS ix_invline_track    ON invoice_line(track_id);

-- Source history used by the warehouse SCD2 dimension.
-- Install once before source changes; safe to rerun on an existing OLTP.
-- The journal is source-side and is committed/rolled back with the customer.
-- It records every tracked change, including several changes between ETL runs.
\set ON_ERROR_STOP on
BEGIN;
LOCK TABLE oltp.customer IN SHARE ROW EXCLUSIVE MODE;
CREATE SCHEMA IF NOT EXISTS etl_source;
CREATE TABLE IF NOT EXISTS etl_source.customer_history (
    history_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id INT NOT NULL,
    email VARCHAR(150) NOT NULL,
    first_name VARCHAR(100), last_name VARCHAR(100),
    city VARCHAR(100), state VARCHAR(100), country VARCHAR(100),
    support_rep_id INT,
    support_rep VARCHAR(200),
    effective_at TIMESTAMP NOT NULL,
    recorded_at TIMESTAMP NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (customer_id, effective_at)
);

-- Baseline: history before installation is unknown. Existing DWH versions
-- are preserved by ETL, never replaced with this baseline.
INSERT INTO etl_source.customer_history
    (customer_id, email, first_name, last_name, city, state, country,
     support_rep_id, support_rep, effective_at)
SELECT c.customer_id, c.email, c.first_name, c.last_name, c.city, c.state,
       c.country, c.support_rep_id, e.first_name || ' ' || e.last_name,
       TIMESTAMP '1900-01-01'
FROM oltp.customer c
LEFT JOIN oltp.employee e ON e.employee_id = c.support_rep_id
WHERE NOT EXISTS (SELECT 1 FROM etl_source.customer_history h
                  WHERE h.customer_id = c.customer_id);

CREATE OR REPLACE FUNCTION etl_source.capture_customer_history()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    previous_time TIMESTAMP;
    change_time TIMESTAMP;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF (NEW.email, NEW.first_name, NEW.last_name, NEW.city, NEW.state,
            NEW.country, NEW.support_rep_id) IS NOT DISTINCT FROM
           (OLD.email, OLD.first_name, OLD.last_name, OLD.city, OLD.state,
            OLD.country, OLD.support_rep_id) THEN
            RETURN NEW;
        END IF;
    END IF;
    SELECT max(effective_at) INTO previous_time
    FROM etl_source.customer_history WHERE customer_id = NEW.customer_id;
    change_time := CASE WHEN previous_time IS NULL THEN TIMESTAMP '1900-01-01'
                        ELSE greatest(clock_timestamp()::timestamp,
                                      previous_time + interval '1 microsecond') END;
    INSERT INTO etl_source.customer_history
        (customer_id, email, first_name, last_name, city, state, country,
         support_rep_id, support_rep, effective_at)
    SELECT NEW.customer_id, NEW.email, NEW.first_name, NEW.last_name,
           NEW.city, NEW.state, NEW.country, NEW.support_rep_id,
           e.first_name || ' ' || e.last_name, change_time
    FROM (VALUES (1)) AS one(n)
    LEFT JOIN oltp.employee e ON e.employee_id = NEW.support_rep_id;
    RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS customer_history_capture ON oltp.customer;
CREATE TRIGGER customer_history_capture
AFTER INSERT OR UPDATE ON oltp.customer
FOR EACH ROW EXECUTE FUNCTION etl_source.capture_customer_history();
COMMIT;

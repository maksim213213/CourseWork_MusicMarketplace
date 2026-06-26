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

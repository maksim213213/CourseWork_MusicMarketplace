# Course Work — Online Music Marketplace (OLTP + OLAP + Power BI)

Database component for a digital music-store application: a normalized **OLTP**
database, a snowflake **OLAP** data warehouse, an idempotent **ETL** process,
and **analytical queries**. PostgreSQL 13+.

## Repository structure

```
.
├── data/                      # initial data as CSV (no surrogate keys)
│   ├── catalog.csv            #   artists / albums / tracks / genres / media types
│   ├── employees.csv          #   staff + manager hierarchy
│   ├── customers.csv          #   customers + assigned support rep
│   ├── sales.csv              #   invoices + invoice lines (denormalized)
│   └── playlists.csv          #   playlist -> track links
├── scripts/
│   ├── 01_oltp_schema.sql     # OLTP schema (11 tables, 3NF)
│   ├── 02_load_oltp.sql       # rerunnable CSV -> OLTP loader
│   ├── 03_olap_schema.sql     # OLAP snowflake DWH (2 facts, SCD2, bridge)
│   ├── 04_etl_oltp_to_olap.sql# rerunnable ETL OLTP -> OLAP (with SCD Type 2)
│   ├── 05_oltp_queries.sql    # 5 insight queries on OLTP
│   ├── 06_olap_queries.sql    # 6 insight queries on OLAP
│   └── 99_oltp_updates.sql    # optional: demo incremental load + SCD2
├── docs/
│   ├── documentation.docx     # full written documentation (required deliverable)
│   ├── schema_oltp.mmd        # OLTP diagram source (Mermaid)
│   └── schema_olap.mmd        # OLAP diagram source (Mermaid)
└── generate_data.py           # script that produced the CSVs
```

## How to run (PostgreSQL)

```bash
createdb music_store
cd <project root>           # so that the data/ paths in the loader resolve
psql -d music_store -f scripts/01_oltp_schema.sql      # 1. create OLTP tables
psql -d music_store -f scripts/02_load_oltp.sql        # 2. load CSV -> OLTP
psql -d music_store -f scripts/03_olap_schema.sql      # 3. create OLAP DWH
psql -d music_store -f scripts/04_etl_oltp_to_olap.sql # 4. ETL OLTP -> OLAP
psql -d music_store -f scripts/05_oltp_queries.sql     # 5. OLTP insights
psql -d music_store -f scripts/06_olap_queries.sql     # 6. OLAP insights
```

Scripts **02** and **04** are idempotent — re-running them loads only new data and
never overwrites unchanged rows. To see incremental load and SCD Type 2 in action:

```bash
psql -d music_store -f scripts/99_oltp_updates.sql       # change 2 customers + add 1 invoice
psql -d music_store -f scripts/04_etl_oltp_to_olap.sql   # ETL creates new SCD2 versions
```

## OLTP logical schema (3NF, 11 tables)

```mermaid
erDiagram
    artist ||--o{ album : has
    album  ||--o{ track : contains
    genre  ||--o{ track : classifies
    media_type ||--o{ track : format
    employee ||--o{ employee : manages
    employee ||--o{ customer : supports
    customer ||--o{ invoice : places
    invoice  ||--o{ invoice_line : contains
    track    ||--o{ invoice_line : sold_as
    playlist ||--o{ playlist_track : groups
    track    ||--o{ playlist_track : appears_in

    artist { int artist_id PK
             varchar name }
    album  { int album_id PK
             varchar title
             int artist_id FK }
    genre  { int genre_id PK
             varchar name }
    media_type { int media_type_id PK
                 varchar name }
    track  { int track_id PK
             varchar name
             int album_id FK
             int media_type_id FK
             int genre_id FK
             int milliseconds
             numeric unit_price }
    employee { int employee_id PK
               varchar email
               int reports_to FK }
    customer { int customer_id PK
               varchar email
               int support_rep_id FK }
    invoice  { int invoice_id PK
               int customer_id FK
               timestamp invoice_date
               numeric total }
    invoice_line { int invoice_line_id PK
                   int invoice_id FK
                   int track_id FK
                   int quantity
                   numeric unit_price }
    playlist { int playlist_id PK
               varchar name }
    playlist_track { int playlist_id FK
                     int track_id FK }
```

## OLAP snowflake schema (2 facts · SCD Type 2 · bridge)

```mermaid
erDiagram
    dim_artist ||--o{ dim_album : "snowflake"
    dim_album  ||--o{ dim_track : "snowflake"
    dim_genre  ||--o{ dim_track : "snowflake"
    dim_media_type ||--o{ dim_track : "snowflake"
    dim_date     ||--o{ fact_sales : when
    dim_customer ||--o{ fact_sales : who
    dim_track    ||--o{ fact_sales : what
    dim_employee ||--o{ fact_sales : rep
    dim_genre    ||--o{ fact_genre_monthly : agg
    dim_playlist ||--o{ bridge_playlist_track : ""
    dim_track    ||--o{ bridge_playlist_track : ""

    dim_customer { int customer_key PK
                   varchar customer_bk
                   varchar city
                   varchar country
                   timestamp valid_from
                   timestamp valid_to
                   boolean is_current }
    fact_sales { int sales_key PK
                 int date_key FK
                 int customer_key FK
                 int track_key FK
                 int employee_key FK
                 numeric line_total }
    fact_genre_monthly { int year
                         int month
                         int genre_key FK
                         int tracks_sold
                         numeric revenue }
    bridge_playlist_track { int playlist_key FK
                            int track_key FK }
```

> **Diagrams as images:** the blocks above render automatically on GitHub/GitLab.
> To export a PNG, paste `docs/schema_oltp.mmd` / `docs/schema_olap.mmd` into
> https://mermaid.live and use *Export → PNG*.

## Notes
- **No surrogate keys in the CSVs** — entities are identified by natural values
  (names, emails, timestamps); the loader generates the surrogate keys.
- **OLAP is stored separately** in schema `olap` (vs `oltp`). To place it in a
  physically separate database, create a `music_store_dwh` database and expose the
  OLTP schema to it via `postgres_fdw` (see documentation.docx).
- Data is synthetic (generated by `generate_data.py`) but models the real
  Music Marketplace domain.

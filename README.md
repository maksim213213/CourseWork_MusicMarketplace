# Online Music Marketplace

Coursework database project: five CSV files feed an 11-table PostgreSQL OLTP
model and a **separate OLAP database** with nine dimensions, two fact tables,
customer history (SCD2) and a playlist bridge.

The updated English project documentation is [docs/documentation.pdf](docs/documentation.pdf).
The older DOCX is retained for reference and has **not** been updated.

## Repository structure

```text
data/                         Five source CSV files, without surrogate keys
scripts/
  01_oltp_schema.sql          OLTP tables + customer history journal and trigger
  02_load_oltp.sql            CSV -> staging -> OLTP
  03_olap_schema.sql          Warehouse creation and legacy schema migration
  04_etl_oltp_to_olap.sql     OLTP -> OLAP synchronization
  05_oltp_queries.sql         Five OLTP analytical queries
  06_olap_queries.sql         Six OLAP analytical queries
docs/
  documentation.pdf          Current English documentation
  documentation.docx         Previous documentation (not current)
  schema_oltp.mmd / .svg      OLTP diagram source and image
  schema_olap.mmd / .svg      OLAP diagram source and image
powerbi/report.pbix           Repaired report with imported warehouse data
tests/test_etl.py             Integration tests in disposable databases
run.py                       Single entry point: setup / etl / queries
generate_data.py              Optional source-data generator (requires Faker)
.env.example                 Connection configuration template
```

The SQL demo is now a test fixture. The extra PowerShell runners were removed;
customer history is installed by script 01. No separate demo or journal script
is needed.

## Setup and daily use

Requirements: Python 3, PostgreSQL and its client tools (`psql`, `pg_dump`).
The SQL targets PostgreSQL 13+; the integration suite was run on **18.4**.
No Python packages are needed for the runner or tests. The setup account needs
database creation privileges, permission to install `postgres_fdw`, and access
to source tables. The source server must accept the FDW password connection.

Run these commands in the project directory:

```powershell
Copy-Item .env.example .env
# Edit .env: set PGUSER, PGPASSWORD, PGHOST, PGPORT and the two database names.
python run.py setup
python run.py queries
```

Copy the template only if `.env` does not already exist. It is ignored by Git;
do not include real credentials in the submission. Default database names are
`music_store` (PGDATABASE) and `music_store_dwh` (DWH_DATABASE).
Put PostgreSQL's `bin` directory on PATH if needed; the runner also discovers
standard Windows installations under `C:/Program Files/PostgreSQL`.

`setup` creates missing databases, creates and loads OLTP, connects the DWH to
the source through read-only foreign tables, creates/upgrades OLAP, and runs ETL.
It can be repeated, but it reloads the CSV files and can reinsert source rows
previously deleted from OLTP. For routine synchronization after source changes use:

```powershell
python run.py etl
```

This command does not reload CSV files. `python run.py queries` runs script 05
against OLTP and script 06 against the DWH. `--source NAME` and `--database NAME`
override the configured source and warehouse for any command.

If migrating an older installation, `setup` copies an existing source `olap`
schema when the destination has none, preserving warehouse keys and history.
The old source schema is retained; subsequent ETL and reporting use the separate
warehouse. A populated warehouse cannot be rebound to a different source.

## Data loading and change handling

The five CSV files contain natural values such as names, emails and invoice
timestamps. Script 02 resolves them to generated OLTP keys. It adds new records
and leaves unchanged business rows alone; it is **not a general CSV edit/delete
synchronizer**. Manager links and invoice totals have explicit reconciliation.

Script 04 synchronizes OLTP changes into OLAP:

- Catalog, employee and playlist attributes use SCD1 updates by stable source ID.
- Customer email, names, city, state, country and representative assignment use
  SCD2. The source trigger journals each change, including multiple changes
  between ETL runs; sales use the version valid at their invoice timestamp.
- Sales are inserted or corrected by `src_invoice_line_id`. Deleted sales and
  playlist links are removed; monthly genre aggregates are reconciled.
- Distinct customers are counted by source customer ID across SCD2 versions.
- Unchanged warehouse rows are not physically updated. ETL uses one transaction,
  a consistent source snapshot, a concurrency guard and integrity checks.

Historical customer versions and unused dimension records are retained. Catalog
corrections reclassify past sales (SCD1); invoice-line prices remain independent
of current catalog prices. Change times from before source journaling cannot be
reconstructed. Do not reset/reuse source IDs or disable the customer trigger.
Direct edits to invoice lines also need an OLTP invoice-total recalculation;
ETL revenue is calculated from the lines.

## Diagrams and queries

![OLTP logical schema](docs/schema_oltp.svg)

![OLAP snowflake schema](docs/schema_olap.svg)

The query scripts cover top tracks, monthly sales, country revenue, genres,
support representatives, customer history and playlist membership. OLTP country
and representative queries use current customer data; OLAP country revenue uses
the customer version at the time of sale.

## Power BI report

Open `powerbi/report.pbix` in Power BI Desktop. It contains imported data from
the working warehouse. Opening, PostgreSQL refresh, DAX execution and all five
pages were checked on **Power BI Desktop 2.158.1177.0**, on 8 October 2026.
The pages are Intro, Total Revenue, Top artists, Revenue by country and Stats.

The repaired model connects all 12 tables to `localhost`, database
`music_store_dwh`, schema `olap`. Customer counts use `src_customer_id` across
SCD2 versions; all historical customer rows remain available to sales facts.
The revenue timeline uses a chronologically sorted month-start date. Year and
genre slicers synchronize across all four analytical pages, and the monthly
genre revenue measure applies the selected year/month context. Amounts use a
neutral decimal format because the source declares no currency. Automatic date
tables were removed, including those derived from SCD2 validity timestamps.

For a new installation, run `python run.py setup` first. For existing source
changes, run `python run.py etl`, then select **Home > Refresh** in Desktop.
If your host or DWH name differs, use **Transform data > Data source settings >
Change Source** for the PostgreSQL source. Enter your own database credentials
when prompted; Power BI does not read the project's `.env` file. The saved
imported data supports viewing without a database refresh; refreshing requires
access to the configured warehouse.

SQL and DAX agree on the saved dataset: **2,827.87 revenue, 422 invoices,
60 distinct customers and 2,713 tracks sold / sales rows**. Tested filters:
Metal gives 393.31 revenue and 57 customers; year 2026 gives 5.94 and one
customer. The report is saved on Intro with the analytical slicers cleared.
Two saved DAX queries provide total and yearly reconciliation checks.

The instructor's original opening error was not reproduced locally, even with
the original file. Compatibility on their computer remains unverified; if it
fails there, record the exact error and Desktop version. Use the tested version
or a newer compatible Desktop release for the repaired file.

## Verification

```powershell
python tests/test_etl.py --separate
# Also test migration from the original schema, if Git commit 342c068 is present:
python tests/test_etl.py --legacy --separate
```

Tests create uniquely named temporary databases and drop them when finished;
they do not modify the configured working databases. Coverage includes a fresh
CLI setup and rerun, changed dimensions/sales, removals, SCD2 time boundaries and
multiple changes, historical representative attribution, distinct customer counts,
unchanged row values and PostgreSQL `xmin`, rollback, and separate-DWH migration.
The full `--legacy --separate` run passed after the structure cleanup.

Expected clean CSV load: **420 invoices, 2,707 sales facts, revenue 2,821.93,
60 customer versions, 1,558 tracks, 803 playlist links**. Revenue has no declared
currency in the source files. The existing working DWH includes earlier demo
sales: **2,713 facts, revenue 2,827.87, 62 customer versions / 60 current**.
These are different datasets, not conflicting expected totals.

Keep the supplied CSVs for reproducible checks. `generate_data.py` is optional
and replaces those files; regenerated data can invalidate the expected totals.

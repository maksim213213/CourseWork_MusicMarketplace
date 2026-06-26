# Defense preparation — Online Music Marketplace (OLTP + OLAP + Power BI)

A practical cheat-sheet for defending the course work. Read it once, then keep
the "Likely questions" section open during the defense.

---

## 1. 60-second project pitch (say this first)
"I built the full database component of a digital music store. There are two
databases: a transactional one (OLTP) in 3rd Normal Form with 11 tables that
runs the application, and an analytical data warehouse (OLAP) built as a
snowflake schema with two fact tables. Initial data comes from CSV files with
no surrogate keys; a rerunnable loader normalizes it into the OLTP database.
A rerunnable ETL process moves data into the warehouse, applying Slowly Changing
Dimension Type 2 to the customer dimension. Finally a Power BI report answers
business questions about revenue by genre, time and country."

---

## 2. Demo order (what to click, live)
1. Show the **OLTP schema** (script 01 / README diagram) — point at 11 tables, 3NF.
2. Show **one CSV** (e.g. sales.csv) — note: no ID columns, only natural values.
3. Run **02_load_oltp.sql** → show the row-count summary.
4. Run it **a second time** → counts don't change → "this proves it's idempotent."
5. Show the **OLAP schema** (script 03) — 2 facts, SCD2 dim_customer, bridge.
6. Run **04_etl** → show summary.
7. Run **99_oltp_updates.sql** (relocate 2 customers) then **04_etl again** →
   run OLAP Q5 → show two versions of a customer → "this is SCD Type 2."
8. Show **Power BI**: click a year / genre slicer → all visuals update.

---

## 3. Concepts in one line each (so you can explain any term)
- **OLTP** — transactional DB for day-to-day operations (inserts/updates), normalized.
- **OLAP** — analytical DB/warehouse optimized for reading & aggregating, denormalized-ish.
- **3NF (3rd Normal Form)** — every non-key column depends on the key, the whole
  key, and nothing but the key; no repeating/derived data → no update anomalies.
- **Surrogate key** — system-generated ID (artist_id). **Natural key** — real-world
  identifier (email, artist name). CSV uses natural keys; loader generates surrogates.
- **Star schema** — facts + flat dimensions. **Snowflake** — dimensions are further
  normalized into sub-dimensions (track → album → artist). I used snowflake.
- **Fact table** — measurable events (sales). **Dimension** — descriptive context
  (who, what, when).
- **Measure** — a number you aggregate (revenue, quantity).
- **Grain** — what one fact row represents (fact_sales = one invoice line).
- **SCD Type 2** — keeps full history of a dimension: when an attribute changes,
  the old row is closed and a new versioned row is opened (valid_from/valid_to/is_current).
- **Bridge table** — resolves a many-to-many relationship (playlist ↔ track).
- **Degenerate dimension** — a source key kept in the fact with no own dimension
  table (src_invoice_id) — I use it to keep the ETL idempotent.
- **ETL** — Extract, Transform, Load: move + clean + aggregate data OLTP → OLAP.
- **Idempotent / rerunnable** — running it again loads only new data, never
  duplicates or overwrites unchanged rows.

---

## 4. Likely questions & strong answers

**Q: Why is your OLTP schema in 3NF? Prove it.**
A: Every descriptive attribute lives in its own table and is referenced by a
foreign key — artist, genre, media type and album are separated out, so a track
stores only foreign keys, not repeated text. There are no transitive
dependencies, so no insert/update/delete anomalies.

**Q: Why these 11 tables / show me the relationships.**
A: artist→album→track (catalog), genre & media_type classify tracks, employee has
a self-reference for the manager hierarchy and supports customers, customer→invoice
→invoice_line→track is the sales chain, and playlist↔track is many-to-many via
playlist_track.

**Q: Why no surrogate keys in the CSV files?**
A: The assignment requires it, and it's good practice — the source data should be
identified by real-world values (names, emails, timestamps). Surrogate keys are an
internal implementation detail, so the loader generates them on insert.

**Q: How does the loader avoid duplicates when re-run?**
A: Raw CSVs go into text staging tables, then I INSERT ... ON CONFLICT DO NOTHING
into the normalized tables using the natural-key unique constraints. Re-running
inserts nothing new because every row already exists.

**Q: How do you turn natural keys into foreign keys during load?**
A: I JOIN the staging rows to the already-loaded parent tables on the natural key
(e.g. join staging.sales to customer on email, to track on track name + album)
and insert the resolved surrogate keys.

**Q: Why is the warehouse a snowflake and not a star?**
A: The catalog is naturally hierarchical — a track belongs to an album which
belongs to an artist. Normalizing those into dim_track → dim_album → dim_artist
(snowflake) avoids repeating artist names across thousands of track rows.

**Q: What are your two facts and why two?**
A: fact_sales at transaction grain (one row per invoice line, additive measures
quantity / line_total) and fact_genre_monthly, an aggregate fact at month × genre
grain. The aggregate is something the OLTP model does NOT contain — that satisfies
"OLAP must contain aggregations and not duplicate OLTP."

**Q: Explain SCD Type 2 and show where it is.**
A: dim_customer keeps history. When a customer's city/state/country/support rep
changes, the ETL closes the current row (is_current = false, valid_to = now) and
inserts a new current version. I can demo it: relocate a customer, re-run ETL, and
the dimension shows two versions with different validity ranges.

**Q: When a customer relocates, which version does an old sale point to?**
A: fact_sales joins the customer version whose [valid_from, valid_to) interval
contains the invoice timestamp, so historical sales keep the old version and new
sales get the new one. That's the whole point of SCD2 — accurate history.

**Q: What is the bridge table for?**
A: A track can be in many playlists and a playlist has many tracks — a pure
many-to-many. bridge_playlist_track resolves it in the dimensional model.

**Q: How is the ETL idempotent?**
A: Dimensions use WHERE NOT EXISTS; fact_sales carries the source keys
(src_invoice_id, src_track_id) with a unique constraint and inserts only rows not
already present; the aggregate fact uses an upsert (ON CONFLICT DO UPDATE) so it's
always recomputed correctly.

**Q: Is the OLAP really separate from the OLTP?**
A: They're in separate schemas (oltp vs olap) so the workloads are isolated and the
warehouse never duplicates the transactional structure. To make it a physically
separate database, I'd create a second database and expose the OLTP tables through
the postgres_fdw extension; the ETL would read foreign tables — same logic.

**Q: Why GENERATED ALWAYS AS IDENTITY instead of SERIAL?**
A: It's the SQL-standard way to define auto-increment surrogate keys in modern
PostgreSQL and prevents accidental manual inserts into the identity column.

**Q: What integrity constraints protect the data?**
A: Primary keys, foreign keys on every relationship, UNIQUE on natural keys
(emails, names, the invoice business key), and CHECK constraints (price ≥ 0,
quantity > 0, milliseconds > 0).

**Q: What does the Power BI report show / where's the data from?**
A: It connects to the olap schema. It has a title, two slicers (year, genre) and
visuals: revenue trend by month (line), top genres/artists (bar), revenue by
country (map) and KPI cards (total revenue, average invoice value, tracks sold).

**Q: Total revenue is only ~2.8K — is that right?**
A: Yes. It's a sample dataset: 60 customers, 420 invoices of individually priced
£0.99 tracks. The per-transaction values are realistic; the totals are small
because the dataset is intentionally small — the original Chinook is the same size.

**Q: Where did the data come from?**
A: It's synthetic, generated by generate_data.py in the music-store domain, exactly
as the assignment's step 1.2 ("generate data") requires — not copied from anywhere.

---

## 5. Final submission checklist (Course Work step 5)
- [ ] OLTP schema (diagram + script 01)
- [ ] OLAP schema (diagram + script 03)
- [ ] CSV files with initial data (data/*.csv)
- [ ] Loader CSV → OLTP (script 02)
- [ ] ETL OLTP → OLAP (script 04)
- [ ] SQL queries for OLTP and OLAP (scripts 05, 06)
- [ ] Power BI report (powerbi/report.pbix)
- [ ] Documentation .doc/.pdf (docs/documentation.*)
- [ ] Everything pushed to GitHub/GitLab, link posted in MS Teams

## 6. Grading map (know where the points are)
OLTP DB 3% · CSV→OLTP loader 6% · OLAP DB 5% · ETL 6% · Power BI 5% ·
**Work defense 10%** → the defense itself is the single biggest item, so rehearse
the demo in section 2 until it's smooth.

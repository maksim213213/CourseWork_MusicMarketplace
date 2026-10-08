-- ============================================================================
-- 06_olap_queries.sql  |  Same questions answered from the OLAP / DWH model
-- Shows how the star/snowflake model answers them faster and adds history.
-- ============================================================================
SET search_path = olap;

-- Q1. Top selling genres (straight from the AGGREGATE fact) ------------------
SELECT g.genre_name,
       SUM(fgm.tracks_sold) AS units_sold,
       SUM(fgm.revenue)     AS revenue
FROM fact_genre_monthly fgm
JOIN dim_genre g ON g.genre_key = fgm.genre_key
GROUP BY g.genre_name
ORDER BY revenue DESC
LIMIT 10;

-- Q2. Monthly revenue trend (transaction fact + date dimension) --------------
SELECT d.year, d.month, d.month_name,
       COUNT(*)            AS lines_sold,
       SUM(f.line_total)   AS revenue
FROM fact_sales f
JOIN dim_date d ON d.date_key = f.date_key
GROUP BY d.year, d.month, d.month_name
ORDER BY d.year, d.month;

-- Q3. Revenue by customer country at the time of the sale -------------------
SELECT c.country,
       COUNT(DISTINCT c.src_customer_id) AS customers,
       SUM(f.line_total)             AS revenue
FROM fact_sales f
JOIN dim_customer c ON c.customer_key = f.customer_key
GROUP BY c.country
ORDER BY revenue DESC;

-- Q4. Top 10 tracks by revenue (snowflake: track -> album -> artist) --------
SELECT da.artist_name, dal.album_title, dt.track_name,
       SUM(f.quantity)   AS units_sold,
       SUM(f.line_total) AS revenue
FROM fact_sales f
JOIN dim_track  dt  ON dt.track_key = f.track_key
JOIN dim_album  dal ON dal.album_key = dt.album_key
JOIN dim_artist da  ON da.artist_key = dal.artist_key
GROUP BY da.artist_name, dal.album_title, dt.track_name
ORDER BY revenue DESC
LIMIT 10;

-- Q5. SCD Type 2 in action: customers with more than one version ------------
SELECT customer_bk, first_name, last_name, city, country,
       valid_from, valid_to, is_current
FROM dim_customer
WHERE src_customer_id IN (SELECT src_customer_id FROM dim_customer
                         GROUP BY src_customer_id HAVING COUNT(*) > 1)
ORDER BY src_customer_id, valid_from;

-- Q6. Biggest playlists (via the bridge table) ------------------------------
SELECT p.playlist_name, COUNT(*) AS tracks
FROM bridge_playlist_track b
JOIN dim_playlist p ON p.playlist_key = b.playlist_key
GROUP BY p.playlist_name
ORDER BY tracks DESC
LIMIT 10;

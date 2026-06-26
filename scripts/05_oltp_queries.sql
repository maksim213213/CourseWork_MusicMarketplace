-- ============================================================================
-- 05_oltp_queries.sql  |  Analytical questions answered from the OLTP database
-- (Same business questions are answered from OLAP in 06_olap_queries.sql.)
-- ============================================================================
SET search_path = oltp;

-- Q1. Top 10 best-selling tracks by revenue ---------------------------------
SELECT ar.name AS artist, al.title AS album, t.name AS track,
       SUM(il.quantity)              AS units_sold,
       SUM(il.unit_price*il.quantity) AS revenue
FROM invoice_line il
JOIN track  t  ON t.track_id  = il.track_id
JOIN album  al ON al.album_id = t.album_id
JOIN artist ar ON ar.artist_id = al.artist_id
GROUP BY ar.name, al.title, t.name
ORDER BY revenue DESC
LIMIT 10;

-- Q2. Monthly sales trend ----------------------------------------------------
SELECT EXTRACT(year  FROM i.invoice_date)::int  AS year,
       EXTRACT(month FROM i.invoice_date)::int  AS month,
       COUNT(DISTINCT i.invoice_id)             AS invoices,
       SUM(il.unit_price*il.quantity)           AS revenue
FROM invoice i
JOIN invoice_line il ON il.invoice_id = i.invoice_id
GROUP BY 1,2
ORDER BY 1,2;

-- Q3. Revenue by customer country -------------------------------------------
SELECT c.country,
       COUNT(DISTINCT c.customer_id) AS customers,
       SUM(il.unit_price*il.quantity) AS revenue
FROM customer c
JOIN invoice i        ON i.customer_id = c.customer_id
JOIN invoice_line il  ON il.invoice_id = i.invoice_id
GROUP BY c.country
ORDER BY revenue DESC;

-- Q4. Top selling genres -----------------------------------------------------
SELECT g.name AS genre,
       SUM(il.quantity)               AS units_sold,
       SUM(il.unit_price*il.quantity) AS revenue
FROM invoice_line il
JOIN track t ON t.track_id = il.track_id
JOIN genre g ON g.genre_id = t.genre_id
GROUP BY g.name
ORDER BY revenue DESC
LIMIT 10;

-- Q5. Sales support agent performance ---------------------------------------
SELECT e.first_name||' '||e.last_name AS support_agent,
       COUNT(DISTINCT c.customer_id)   AS customers,
       SUM(il.unit_price*il.quantity)  AS revenue
FROM employee e
JOIN customer c       ON c.support_rep_id = e.employee_id
JOIN invoice  i       ON i.customer_id    = c.customer_id
JOIN invoice_line il  ON il.invoice_id    = i.invoice_id
GROUP BY support_agent
ORDER BY revenue DESC;

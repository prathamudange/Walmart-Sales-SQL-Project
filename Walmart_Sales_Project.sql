/* =============================================================================
   WALMART SALES ANALYSIS  |  MySQL 8.0
   -----------------------------------------------------------------------------
   Dataset : Walmart sales dataset (Kaggle) - 1,000 invoices, Jan-Mar 2019,
             3 branches (A, B, C), 6 product lines.
   Goal    : Answer business questions on branch performance, product mix,
             customer behaviour, sales timing, payments and customer ratings.
   Skills  : DDL/DML, data loading, feature engineering, data validation,
             aggregation, JOINs, subqueries, CASE, window functions, CTEs,
             views, stored procedures, indexing.

   DATA NOTES (read before interpreting results)
   1. The dataset is synthetic. Currency is not specified, so values are
      shown as "currency units".
   2. 'total' includes 5% tax. cogs = unit_price * quantity,
      total = cogs + vat.
   3. 'gross_income' is exactly equal to 'vat' and 'gross_margin_pct' is the
      same value on every row (4.7619%). So "profit" here is just tax and
      cannot be used to compare product lines or branches. Revenue (total)
      is used as the main performance metric instead. Section 3 proves this.
   4. The data covers only 3 months, so trend analysis is limited.

   HOW TO RUN
   1. Put WalmartSalesData.csv in the 'data' folder of this repo.
   2. Edit the file path in the LOAD DATA statement in Section 1.
   3. Start the client with local_infile enabled:
        mysql --local-infile=1 -u root -p
      and run:  SOURCE Walmart_Sales_Project.sql;
      (If MySQL blocks it, run once:  SET GLOBAL local_infile = 1;)
   ========================================================================== */


/* =============================================================================
   1. DATABASE, SCHEMA AND DATA LOAD
   ========================================================================== */

CREATE DATABASE IF NOT EXISTS sales_data_walmart;
USE sales_data_walmart;

DROP VIEW  IF EXISTS v_branch_kpi;
DROP TABLE IF EXISTS sales;
DROP TABLE IF EXISTS dim_branch;
DROP TABLE IF EXISTS dim_product_line;

CREATE TABLE sales (
    invoice_id       VARCHAR(30)   NOT NULL PRIMARY KEY,
    branch           VARCHAR(5)    NOT NULL,
    city             VARCHAR(30)   NOT NULL,
    customer_type    VARCHAR(30)   NOT NULL,
    gender           VARCHAR(10)   NOT NULL,
    product_line     VARCHAR(100)  NOT NULL,
    unit_price       DECIMAL(10,2) NOT NULL,
    quantity         INT           NOT NULL,
    vat              DECIMAL(10,4) NOT NULL,   -- 5% tax
    total            DECIMAL(12,4) NOT NULL,   -- cogs + vat
    sale_date        DATE          NOT NULL,
    sale_time        TIME          NOT NULL,
    payment_method   VARCHAR(15)   NOT NULL,
    cogs             DECIMAL(10,2) NOT NULL,
    gross_margin_pct DECIMAL(11,9),
    gross_income     DECIMAL(12,4) NOT NULL,
    rating           DECIMAL(3,1)
);

-- The CSV stores dates as dd-mm-yyyy, so they are converted with STR_TO_DATE.
-- (The Workbench import wizard misreads this format, so LOAD DATA is used.)
LOAD DATA LOCAL INFILE 'data/WalmartSalesData.csv'
INTO TABLE sales
FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"'
LINES TERMINATED BY '\r\n'
IGNORE 1 LINES
(invoice_id, branch, city, customer_type, gender, product_line, unit_price,
 quantity, vat, total, @sale_date, sale_time, payment_method, cogs,
 gross_margin_pct, gross_income, rating)
SET sale_date = STR_TO_DATE(@sale_date, '%d-%m-%Y');
-- If your CSV uses Unix line endings (\n), change '\r\n' to '\n'.

SELECT COUNT(*) AS rows_loaded FROM sales;   -- expected: 1000


/* =============================================================================
   2. FEATURE ENGINEERING AND DIMENSION TABLES
   ========================================================================== */

SET SQL_SAFE_UPDATES = 0;

-- 2.1 Derived columns
ALTER TABLE sales
    ADD COLUMN time_of_day VARCHAR(20),
    ADD COLUMN day_name    VARCHAR(10),
    ADD COLUMN month_name  VARCHAR(20),
    ADD COLUMN day_type    VARCHAR(10);

UPDATE sales
SET time_of_day = CASE
                      WHEN sale_time < '12:00:00' THEN 'Morning'     -- before 12:00
                      WHEN sale_time < '16:00:00' THEN 'Afternoon'   -- 12:00 to 15:59
                      ELSE 'Evening'                                 -- 16:00 onwards
                  END,
    day_name    = DAYNAME(sale_date),
    month_name  = MONTHNAME(sale_date),
    day_type    = CASE WHEN DAYOFWEEK(sale_date) IN (1, 7) THEN 'Weekend' ELSE 'Weekday' END;

-- 2.2 Dimension tables (small star schema, used for the JOIN queries below)
CREATE TABLE dim_branch (
    branch VARCHAR(5)  NOT NULL PRIMARY KEY,
    city   VARCHAR(30) NOT NULL
);

INSERT INTO dim_branch (branch, city)
SELECT DISTINCT branch, city FROM sales;

CREATE TABLE dim_product_line (
    product_line_id INT AUTO_INCREMENT PRIMARY KEY,
    product_line    VARCHAR(100) NOT NULL UNIQUE
);

INSERT INTO dim_product_line (product_line)
SELECT DISTINCT product_line FROM sales ORDER BY product_line;

ALTER TABLE sales ADD COLUMN product_line_id INT;

UPDATE sales s
JOIN dim_product_line p ON s.product_line = p.product_line
SET s.product_line_id = p.product_line_id;

ALTER TABLE sales
    ADD CONSTRAINT fk_sales_branch       FOREIGN KEY (branch)          REFERENCES dim_branch (branch),
    ADD CONSTRAINT fk_sales_product_line FOREIGN KEY (product_line_id) REFERENCES dim_product_line (product_line_id);

DESCRIBE sales;


/* =============================================================================
   3. DATA VALIDATION AND EDA
   ========================================================================== */

-- 3.1 Row count, date range and distinct categories
SELECT COUNT(*) AS total_rows, MIN(sale_date) AS first_date, MAX(sale_date) AS last_date,
       MIN(sale_time) AS first_time, MAX(sale_time) AS last_time
FROM sales;

SELECT DISTINCT city          FROM sales;
SELECT DISTINCT product_line  FROM sales ORDER BY product_line;
SELECT DISTINCT payment_method FROM sales;

-- 3.2 NULL check (per column group)
SELECT SUM(rating IS NULL)           AS null_rating,
       SUM(gross_margin_pct IS NULL) AS null_margin,
       SUM(time_of_day IS NULL)      AS null_time_of_day,
       SUM(product_line_id IS NULL)  AS unmapped_product_line
FROM sales;

-- 3.3 Duplicate invoice check (expected: no rows)
SELECT invoice_id, COUNT(*) AS cnt
FROM sales
GROUP BY invoice_id
HAVING COUNT(*) > 1;

-- 3.4 Value range sanity check
SELECT MIN(quantity) AS min_qty, MAX(quantity) AS max_qty,
       MIN(unit_price) AS min_price, MAX(unit_price) AS max_price,
       MIN(rating) AS min_rating, MAX(rating) AS max_rating
FROM sales;

-- 3.5 Each branch should map to exactly one city
SELECT branch, COUNT(DISTINCT city) AS cities FROM sales GROUP BY branch;

-- 3.6 Do the money columns reconcile? (expected: 0 mismatches)
SELECT SUM(ABS(unit_price * quantity - cogs) > 0.01)   AS cogs_mismatch,
       SUM(ABS(cogs + vat - total)           > 0.01)   AS total_mismatch,
       SUM(ABS(vat - gross_income)           > 0.0001) AS income_vs_vat_mismatch
FROM sales;

-- 3.7 Key finding: gross margin is one constant value, and gross income = tax
SELECT DISTINCT gross_margin_pct FROM sales;

SELECT ROUND(SUM(gross_income), 2) AS total_gross_income,
       ROUND(SUM(vat), 2)          AS total_vat,
       ROUND(SUM(gross_income) * 100 / SUM(total), 4) AS gross_income_pct_of_revenue
FROM sales;
-- Conclusion: "profit" in this dataset is only the 5% tax, so product lines
-- and branches are compared on revenue (total), not profit.


/* =============================================================================
   4. SALES PERFORMANCE
   ========================================================================== */

-- 4.1 Revenue and order count by branch
SELECT branch, city, COUNT(*) AS orders, ROUND(SUM(total), 2) AS revenue
FROM sales
GROUP BY branch, city
ORDER BY revenue DESC;

-- 4.2 Best-selling product lines by quantity and revenue
SELECT product_line, SUM(quantity) AS units_sold, ROUND(SUM(total), 2) AS revenue
FROM sales
GROUP BY product_line
ORDER BY units_sold DESC;

-- 4.3 Revenue by month (calendar order)
SELECT MONTH(sale_date) AS month_no, month_name, ROUND(SUM(total), 2) AS revenue
FROM sales
GROUP BY MONTH(sale_date), month_name
ORDER BY month_no;

-- 4.4 Product lines with revenue above 55,000 (HAVING)
SELECT product_line, ROUND(SUM(total), 2) AS revenue
FROM sales
GROUP BY product_line
HAVING SUM(total) > 55000
ORDER BY revenue DESC;

-- 4.5 Core KPIs: average order value (AOV) and items per order
SELECT COUNT(*)                   AS orders,
       ROUND(SUM(total), 2)       AS revenue,
       ROUND(AVG(total), 2)       AS avg_order_value,
       ROUND(AVG(quantity), 2)    AS avg_items_per_order,
       ROUND(AVG(rating), 2)      AS avg_rating
FROM sales;




/* =============================================================================
   5. CUSTOMER ANALYSIS
   ========================================================================== */

-- 5.1 Member vs Normal: who spends more?
SELECT customer_type, COUNT(*) AS orders, ROUND(AVG(total), 2) AS avg_spend,
       ROUND(AVG(quantity), 2) AS avg_items, ROUND(SUM(total), 2) AS revenue
FROM sales
GROUP BY customer_type;

-- 5.2 Gender split per branch
SELECT branch, gender, COUNT(*) AS orders
FROM sales
GROUP BY branch, gender
ORDER BY branch, gender;



-- 5.3 What does each customer type buy? (orders and average spend per product line)
SELECT product_line,
       SUM(customer_type = 'Member')                                   AS member_orders,
       SUM(customer_type = 'Normal')                                   AS normal_orders,
       ROUND(AVG(CASE WHEN customer_type = 'Member' THEN total END), 2) AS member_avg_spend,
       ROUND(AVG(CASE WHEN customer_type = 'Normal' THEN total END), 2) AS normal_avg_spend
FROM sales
GROUP BY product_line
ORDER BY product_line;


-- 5.5 Gender x time of day
SELECT gender, time_of_day, COUNT(*) AS orders, ROUND(SUM(total), 2) AS revenue
FROM sales
GROUP BY gender, time_of_day
ORDER BY gender, FIELD(time_of_day, 'Morning', 'Afternoon', 'Evening');


/* =============================================================================
   6. TIME-BASED ANALYSIS
   ========================================================================== */

-- 6.1 Revenue by day of week and time of day
SELECT day_name, time_of_day, ROUND(SUM(total), 2) AS revenue
FROM sales
GROUP BY day_name, time_of_day
ORDER BY FIELD(day_name, 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'),
         FIELD(time_of_day, 'Morning', 'Afternoon', 'Evening');


-- 6.2 Peak hours
SELECT HOUR(sale_time) AS hr, COUNT(*) AS orders, ROUND(SUM(total), 2) AS revenue
FROM sales
GROUP BY HOUR(sale_time)
ORDER BY orders DESC;

-- 6.3 Weekday vs weekend (averaged per day, since there are more weekdays)
SELECT day_type, COUNT(DISTINCT sale_date) AS days, COUNT(*) AS orders,
       ROUND(SUM(total), 2) AS revenue,
       ROUND(SUM(total) / COUNT(DISTINCT sale_date), 2) AS revenue_per_day
FROM sales
GROUP BY day_type;

-- 6.4 Hour x branch order counts (use this output for a heatmap in Excel / Power BI)
SELECT HOUR(sale_time) AS hr,
       SUM(branch = 'A') AS branch_a,
       SUM(branch = 'B') AS branch_b,
       SUM(branch = 'C') AS branch_c
FROM sales
GROUP BY HOUR(sale_time)
ORDER BY hr;


/* =============================================================================
   7. PAYMENT AND RATING ANALYSIS
   ========================================================================== */

-- 7.1 Payment method share
SELECT payment_method, COUNT(*) AS orders,
       ROUND(COUNT(*) * 100.0 / (SELECT COUNT(*) FROM sales), 2) AS pct_of_orders,
       ROUND(AVG(total), 2) AS avg_spend
FROM sales
GROUP BY payment_method
ORDER BY orders DESC;

-- 7.2 Average rating by branch and product line
SELECT branch, product_line, ROUND(AVG(rating), 2) AS avg_rating
FROM sales
GROUP BY branch, product_line
ORDER BY avg_rating DESC
LIMIT 10;

-- 7.3 Average rating by branch, time of day and day of week
SELECT branch, ROUND(AVG(rating), 2) AS avg_rating FROM sales GROUP BY branch ORDER BY avg_rating DESC;

SELECT time_of_day, ROUND(AVG(rating), 2) AS avg_rating
FROM sales GROUP BY time_of_day
ORDER BY FIELD(time_of_day, 'Morning', 'Afternoon', 'Evening');

SELECT day_name, ROUND(AVG(rating), 2) AS avg_rating
FROM sales GROUP BY day_name
ORDER BY FIELD(day_name, 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday');

-- 7.4 Does a higher rating go with higher spend?
SELECT CASE WHEN rating < 5 THEN '1. Low (<5)'
            WHEN rating < 7 THEN '2. Medium (5-6.9)'
            WHEN rating < 9 THEN '3. Good (7-8.9)'
            ELSE                 '4. Excellent (9+)' END AS rating_band,
       COUNT(*) AS orders, ROUND(AVG(total), 2) AS avg_spend
FROM sales
GROUP BY rating_band
ORDER BY rating_band;

-- 7.5 Where are the low-rated invoices (rating below 5)?
SELECT branch, product_line, COUNT(*) AS low_rated_orders
FROM sales
WHERE rating < 5
GROUP BY branch, product_line
ORDER BY low_rated_orders DESC
LIMIT 10;


/* =============================================================================
   8. JOINS
   Joins use the dim_branch and dim_product_line tables created in Section 2.
   ========================================================================== */

-- 8.1 INNER JOIN: revenue by branch and product line using both dimensions
SELECT b.branch, b.city, p.product_line,
       COUNT(*) AS orders, ROUND(SUM(s.total), 2) AS revenue
FROM sales s
JOIN dim_branch       b ON s.branch = b.branch
JOIN dim_product_line p ON s.product_line_id = p.product_line_id
GROUP BY b.branch, b.city, p.product_line
ORDER BY revenue DESC
LIMIT 10;

-- 8.2 CROSS JOIN + LEFT JOIN: full branch x product-line grid.
--     Combinations with no sales would show 0 instead of disappearing.
SELECT b.branch, p.product_line,
       COUNT(s.invoice_id) AS orders, COALESCE(ROUND(SUM(s.total), 2), 0) AS revenue
FROM dim_branch b
CROSS JOIN dim_product_line p
LEFT JOIN sales s ON s.branch = b.branch AND s.product_line_id = p.product_line_id
GROUP BY b.branch, p.product_line
ORDER BY b.branch, revenue DESC
LIMIT 10;

-- 8.3 Join to a derived table: how many invoices beat their own branch's average?
SELECT s.branch, COUNT(*) AS invoices_above_branch_avg,
       ROUND(COUNT(*) * 100.0 / MAX(a.branch_orders), 2) AS pct_of_branch_orders,
       ROUND(MAX(a.avg_total), 2) AS branch_avg_order_value
FROM sales s
JOIN (SELECT branch, AVG(total) AS avg_total, COUNT(*) AS branch_orders
      FROM sales GROUP BY branch) a ON s.branch = a.branch
WHERE s.total > a.avg_total
GROUP BY s.branch;



/* =============================================================================
   9. SUBQUERIES AND CASE
   ========================================================================== */

-- 9.1 Product lines whose average order value beats the overall average
SELECT product_line, ROUND(AVG(total), 2) AS avg_order_value
FROM sales
GROUP BY product_line
HAVING AVG(total) > (SELECT AVG(total) FROM sales)
ORDER BY avg_order_value DESC;

-- 9.2 Label each invoice as Above / Below average (first 10 rows)
SELECT invoice_id, total,
       CASE WHEN total > (SELECT AVG(total) FROM sales) THEN 'Above average'
            ELSE 'Below average' END AS sales_label
FROM sales
LIMIT 10;

-- 9.3 Second-highest invoice
SELECT MAX(total) AS second_highest_total
FROM sales
WHERE total < (SELECT MAX(total) FROM sales);

-- 9.4 Pivot with CASE: revenue by payment method as columns, per branch
SELECT branch,
       ROUND(SUM(CASE WHEN payment_method = 'Cash'        THEN total END), 2) AS cash,
       ROUND(SUM(CASE WHEN payment_method = 'Ewallet'     THEN total END), 2) AS ewallet,
       ROUND(SUM(CASE WHEN payment_method = 'Credit card' THEN total END), 2) AS credit_card
FROM sales
GROUP BY branch;



/* =============================================================================
   10. ADVANCED: VIEW, OUTLIERS, STORED PROCEDURE, INDEX
   ========================================================================== */

-- 10.1 View: branch KPI summary
CREATE VIEW v_branch_kpi AS
SELECT b.branch, b.city,
       COUNT(*)                          AS orders,
       ROUND(SUM(s.total), 2)            AS revenue,
       ROUND(AVG(s.total), 2)            AS avg_order_value,
       ROUND(AVG(s.quantity), 2)         AS avg_items_per_order,
       ROUND(AVG(s.rating), 2)           AS avg_rating,
       ROUND(SUM(s.total) * 100 / (SELECT SUM(total) FROM sales), 2) AS revenue_share_pct
FROM sales s
JOIN dim_branch b ON s.branch = b.branch
GROUP BY b.branch, b.city;

SELECT * FROM v_branch_kpi ORDER BY revenue DESC;




-- 10.2 Index: compare the query plan before and after
EXPLAIN SELECT branch, SUM(total) FROM sales
WHERE branch = 'A' AND sale_date BETWEEN '2019-02-01' AND '2019-02-28'
GROUP BY branch;

CREATE INDEX idx_branch_date ON sales (branch, sale_date);

EXPLAIN SELECT branch, SUM(total) FROM sales
WHERE branch = 'A' AND sale_date BETWEEN '2019-02-01' AND '2019-02-28'
GROUP BY branch;
-- With only 1,000 rows the optimizer may still choose a full scan. The index
-- matters as the table grows.

SET SQL_SAFE_UPDATES = 1;

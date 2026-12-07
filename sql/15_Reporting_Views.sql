-- =====================================================================================
-- DL3004 Final Project - Phase 3  |  03_Reporting_Views.sql
-- Reporting views (schema project_reporting) - the semantic layer that Power BI connects to.
--
--   REQUIRED by the brief
--     vw_monthly_sales        one row per month           - revenue, orders, AOV, growth
--     vw_customer_analysis    one row per customer        - lifetime value, frequency, recency, segment
--     vw_product_performance  one row per dish            - units, revenue, rank, Pareto (ABC) class
--   SUPPORTING (added so every dashboard page can be fed from a view; they use the same definitions)
--     vw_daily_sales          one row per date            - sales-trend line, day-of-week analysis
--     vw_regional_sales       month x region x city x channel - regional analysis, region x channel matrix
--
-- Every view is built only from star joins on project_dw (fact -> dimensions) and is safe to re-run
-- (CREATE OR REPLACE).  Business rules:
--   * revenue            = food value after discount of COMPLETED (Delivered) orders        [BR-02]
--   * full trading day   = a date with >= 100 orders; 19-Feb, 22-Mar and 07-Apr-2022 hold only 12-14
--                          after-midnight orders and are NOT counted as trading days
--   * 'Unknown' customer / region = guest checkouts and unmapped drop-off zones; kept so totals reconcile
-- Run:  psql -d swiftbite_dw -f 03_Reporting_Views.sql
-- =====================================================================================
SET search_path = project_reporting, project_dw, public;


-- -------------------------------------------------------------------------------------
-- 1. vw_monthly_sales   (grain: month)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW project_reporting.vw_monthly_sales AS
WITH daily AS (
    SELECT d.year_month, d.year_number, d.month_number, d.month_name, d.full_date,
           COUNT(*)                                                                                 AS orders_placed,
           COUNT(*) FILTER (WHERE s.status_group = 'Completed')                                     AS orders_completed,
           COUNT(*) FILTER (WHERE f.cancelled_flag = 1)                                             AS orders_cancelled,
           SUM(f.order_subtotal_amount - f.order_discount_amount) FILTER (WHERE s.status_group = 'Completed') AS revenue,
           SUM(f.order_subtotal_amount)   FILTER (WHERE s.status_group = 'Completed')               AS gross_sales,
           SUM(f.order_discount_amount)   FILTER (WHERE s.status_group = 'Completed')               AS discount_amount,
           SUM(f.order_subtotal_amount - f.order_discount_amount) FILTER (WHERE f.cancelled_flag = 1) AS lost_revenue
    FROM project_dw.fact_delivery f
    JOIN project_dw.dim_date         d ON d.date_key         = f.order_placed_date_key
    JOIN project_dw.dim_order_status s ON s.order_status_key = f.order_status_key
    GROUP BY d.year_month, d.year_number, d.month_number, d.month_name, d.full_date
), monthly AS (
    SELECT year_month, year_number, month_number, month_name,
           MIN(full_date)                                                AS first_order_date,
           MAX(full_date) FILTER (WHERE orders_placed >= 100)            AS last_full_day,
           COUNT(*) FILTER (WHERE orders_placed >= 100)                  AS full_trading_days,
           SUM(orders_placed)                                            AS orders_placed,
           SUM(orders_completed)                                         AS orders_completed,
           SUM(orders_cancelled)                                         AS orders_cancelled,
           SUM(revenue)                                                  AS revenue,
           SUM(gross_sales)                                              AS gross_sales,
           SUM(discount_amount)                                          AS discount_amount,
           SUM(lost_revenue)                                             AS lost_revenue,
           SUM(revenue) FILTER (WHERE orders_placed >= 100)              AS revenue_full_days
    FROM daily
    GROUP BY year_month, year_number, month_number, month_name
), customers AS (
    SELECT d.year_month, COUNT(DISTINCT c.customer_id) FILTER (WHERE c.customer_key > 0) AS active_customers
    FROM project_dw.fact_delivery f
    JOIN project_dw.dim_date         d ON d.date_key         = f.order_placed_date_key
    JOIN project_dw.dim_customer     c ON c.customer_key     = f.customer_key
    JOIN project_dw.dim_order_status s ON s.order_status_key = f.order_status_key AND s.status_group = 'Completed'
    GROUP BY d.year_month
), commission AS (
    SELECT d.year_month, SUM(i.platform_commission_amount) AS commission_revenue
    FROM project_dw.fact_order_item i
    JOIN project_dw.dim_date         d ON d.date_key         = i.order_date_key
    JOIN project_dw.dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
    GROUP BY d.year_month
), calc AS (
    SELECT m.*, c.active_customers, k.commission_revenue,
           ROUND(m.revenue_full_days / NULLIF(m.full_trading_days, 0), 2) AS avg_daily_revenue
    FROM monthly m
    LEFT JOIN customers  c USING (year_month)
    LEFT JOIN commission k USING (year_month)
)
SELECT year_month, year_number, month_number, month_name, first_order_date, last_full_day, full_trading_days,
       orders_placed, orders_completed, orders_cancelled,
       ROUND(100.0 * orders_cancelled / NULLIF(orders_placed, 0), 2)                         AS cancellation_rate_pct,
       active_customers,
       gross_sales, discount_amount, revenue, commission_revenue, lost_revenue,
       ROUND(revenue / NULLIF(orders_completed, 0), 2)                                       AS avg_order_value,
       avg_daily_revenue,
       LAG(revenue)           OVER w                                                         AS revenue_prev_month,
       ROUND(100.0 * (revenue - LAG(revenue) OVER w) / NULLIF(LAG(revenue) OVER w, 0), 2)  AS growth_pct,
       ROUND(100.0 * (avg_daily_revenue - LAG(avg_daily_revenue) OVER w) / NULLIF(LAG(avg_daily_revenue) OVER w, 0), 2) AS daily_run_rate_growth_pct
FROM calc
WINDOW w AS (ORDER BY year_month)
ORDER BY year_month;
COMMENT ON VIEW project_reporting.vw_monthly_sales IS
    'One row per month. growth_pct is raw MoM; daily_run_rate_growth_pct compares revenue per FULL trading day (use this one: Feb/Apr are partial months).';


-- -------------------------------------------------------------------------------------
-- 2. vw_customer_analysis   (grain: customer, current profile)
--    Orders are collected across ALL Type 2 versions of the customer (grouped by the business key).
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW project_reporting.vw_customer_analysis AS
WITH data_end AS (
    SELECT MAX(order_placed_ts)::date AS data_end_date FROM project_dw.fact_delivery
), cust AS (
    SELECT c.customer_id,
           COUNT(*)                                                                      AS orders_placed,
           COUNT(*) FILTER (WHERE s.status_group = 'Completed')                          AS orders_completed,
           COUNT(*) FILTER (WHERE f.cancelled_flag = 1)                                  AS orders_cancelled,
           SUM(f.order_subtotal_amount - f.order_discount_amount) FILTER (WHERE s.status_group = 'Completed') AS lifetime_revenue,
           SUM(f.order_discount_amount) FILTER (WHERE s.status_group = 'Completed')      AS discount_received,
           COUNT(*) FILTER (WHERE f.promotion_key > 0 AND s.status_group = 'Completed')  AS promo_orders,
           COUNT(DISTINCT f.order_placed_date_key) FILTER (WHERE s.status_group = 'Completed') AS active_days,
           MIN(f.order_placed_ts)::date                                                  AS first_order_date,
           MAX(f.order_placed_ts) FILTER (WHERE s.status_group = 'Completed')::date      AS last_order_date,
           ROUND(AVG(f.customer_rating), 2)                                              AS avg_rating_given,
           ROUND(AVG(f.total_delivery_minutes), 1)                                       AS avg_delivery_minutes_experienced
    FROM project_dw.fact_delivery f
    JOIN project_dw.dim_customer     c ON c.customer_key     = f.customer_key AND c.customer_key > 0
    JOIN project_dw.dim_order_status s ON s.order_status_key = f.order_status_key
    GROUP BY c.customer_id
), scored AS (
    SELECT cu.*, e.data_end_date,
           (e.data_end_date - cu.last_order_date)                                        AS days_since_last_order,
           CASE WHEN cu.lifetime_revenue IS NOT NULL
                THEN NTILE(4) OVER (ORDER BY cu.lifetime_revenue DESC NULLS LAST) END    AS value_quartile
    FROM cust cu CROSS JOIN data_end e
)
SELECT p.customer_id, p.customer_name, p.gender, p.age_band, p.signup_date, p.tenure_band, p.acquisition_channel,
       p.customer_segment, p.loyalty_tier, p.is_subscriber, p.home_city,
       sc.orders_placed, sc.orders_completed, sc.orders_cancelled,
       ROUND(100.0 * sc.orders_cancelled / NULLIF(sc.orders_placed, 0), 2)               AS cancellation_rate_pct,
       COALESCE(sc.lifetime_revenue, 0)                                                  AS lifetime_revenue,
       ROUND(sc.lifetime_revenue / NULLIF(sc.orders_completed, 0), 2)                    AS avg_order_value,
       COALESCE(sc.discount_received, 0)                                                 AS discount_received,
       sc.promo_orders, sc.active_days, sc.first_order_date, sc.last_order_date, sc.days_since_last_order,
       sc.avg_rating_given, sc.avg_delivery_minutes_experienced,
       CASE sc.value_quartile WHEN 1 THEN '1. Top 25%' WHEN 2 THEN '2. Upper-middle' WHEN 3 THEN '3. Lower-middle'
                              WHEN 4 THEN '4. Bottom 25%' ELSE '5. No completed order' END AS value_tier,
       CASE WHEN sc.orders_completed IS NULL OR sc.orders_completed = 0 THEN '0'
            WHEN sc.orders_completed = 1 THEN '1' WHEN sc.orders_completed <= 3 THEN '2-3'
            WHEN sc.orders_completed <= 6 THEN '4-6' ELSE '7+' END                       AS frequency_band,
       CASE WHEN sc.days_since_last_order IS NULL THEN 'No completed order'
            WHEN sc.days_since_last_order <= 7  THEN '1. Active (0-7 days)'
            WHEN sc.days_since_last_order <= 21 THEN '2. Cooling (8-21 days)'
            WHEN sc.days_since_last_order <= 45 THEN '3. At risk (22-45 days)'
            ELSE '4. Lapsed (46+ days)' END                                              AS recency_band
FROM project_dw.dim_customer p
JOIN scored sc ON sc.customer_id = p.customer_id
WHERE p.is_current AND p.customer_key > 0;
COMMENT ON VIEW project_reporting.vw_customer_analysis IS
    'One row per identified customer (current Type 2 profile). Guest checkouts are excluded. Contains personal data (name): mask for non-privileged users.';


-- -------------------------------------------------------------------------------------
-- 3. vw_product_performance   (grain: dish = item name x cuisine x category)
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW project_reporting.vw_product_performance AS
WITH prod AS (
    SELECT mi.item_name, mi.cuisine_type, mi.item_category,
           MAX(mi.dietary_type)                                                          AS dietary_type,
           COUNT(DISTINCT i.restaurant_key)                                              AS restaurant_versions_selling,
           SUM(i.quantity)            FILTER (WHERE s.status_group = 'Completed')        AS units_sold,
           COUNT(DISTINCT i.order_id) FILTER (WHERE s.status_group = 'Completed')        AS orders_containing,
           SUM(i.gross_item_amount)   FILTER (WHERE s.status_group = 'Completed')        AS gross_sales,
           SUM(i.item_discount_amount) FILTER (WHERE s.status_group = 'Completed')       AS discount_amount,
           SUM(i.net_item_amount)     FILTER (WHERE s.status_group = 'Completed')        AS revenue,
           SUM(i.platform_commission_amount) FILTER (WHERE s.status_group = 'Completed') AS commission_revenue,
           SUM(i.quantity)            FILTER (WHERE s.status_group IN ('Cancelled', 'Failed')) AS units_cancelled,
           SUM(i.net_item_amount)     FILTER (WHERE s.status_group IN ('Cancelled', 'Failed')) AS lost_revenue
    FROM project_dw.fact_order_item i
    JOIN project_dw.dim_menu_item    mi ON mi.menu_item_key  = i.menu_item_key
    JOIN project_dw.dim_order_status s  ON s.order_status_key = i.order_status_key
    GROUP BY mi.item_name, mi.cuisine_type, mi.item_category
), ranked AS (
    SELECT p.*,
           RANK()       OVER (ORDER BY p.revenue DESC NULLS LAST)                                   AS revenue_rank,
           RANK()       OVER (PARTITION BY p.cuisine_type ORDER BY p.revenue DESC NULLS LAST)       AS rank_in_cuisine,
           SUM(p.revenue) OVER (ORDER BY p.revenue DESC NULLS LAST, p.item_name
                                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) / NULLIF(SUM(p.revenue) OVER (), 0) AS cumulative_share
    FROM prod p
)
SELECT item_name, cuisine_type, item_category, dietary_type, restaurant_versions_selling,
       COALESCE(units_sold, 0) AS units_sold, COALESCE(orders_containing, 0) AS orders_containing,
       COALESCE(gross_sales, 0) AS gross_sales, COALESCE(discount_amount, 0) AS discount_amount,
       COALESCE(revenue, 0) AS revenue, COALESCE(commission_revenue, 0) AS commission_revenue,
       ROUND(revenue / NULLIF(units_sold, 0), 2)                                        AS avg_selling_price,
       ROUND(100.0 * revenue / SUM(revenue) OVER (), 3)                                 AS revenue_share_pct,
       revenue_rank, rank_in_cuisine,
       ROUND(100.0 * cumulative_share, 2)                                               AS cumulative_share_pct,
       CASE WHEN cumulative_share <= 0.80 THEN 'A' WHEN cumulative_share <= 0.95 THEN 'B' ELSE 'C' END AS abc_class,
       COALESCE(units_cancelled, 0) AS units_cancelled, COALESCE(lost_revenue, 0) AS lost_revenue,
       ROUND(100.0 * COALESCE(units_cancelled, 0) / NULLIF(COALESCE(units_sold, 0) + COALESCE(units_cancelled, 0), 0), 2) AS item_cancellation_rate_pct
FROM ranked;
COMMENT ON VIEW project_reporting.vw_product_performance IS
    'One row per dish. abc_class: A = dishes that make the first 80% of revenue, B = next 15%, C = last 5% (Pareto).';


-- -------------------------------------------------------------------------------------
-- 4. vw_daily_sales   (supporting; grain: date)  -> sales-trend line chart and day-of-week analysis
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW project_reporting.vw_daily_sales AS
WITH daily AS (
    SELECT d.full_date, d.year_month, d.day_name, d.day_of_week_number, d.is_weekend,
           COUNT(*)                                                                        AS orders_placed,
           COUNT(*) FILTER (WHERE s.status_group = 'Completed')                            AS orders_completed,
           COUNT(*) FILTER (WHERE f.cancelled_flag = 1)                                    AS orders_cancelled,
           SUM(f.order_subtotal_amount - f.order_discount_amount) FILTER (WHERE s.status_group = 'Completed') AS revenue,
           SUM(f.delivered_on_time_flag)                                                   AS on_time_orders,
           COUNT(f.delivered_on_time_flag)                                                 AS delivered_orders,
           ROUND(AVG(f.total_delivery_minutes), 2)                                         AS avg_delivery_minutes
    FROM project_dw.fact_delivery f
    JOIN project_dw.dim_date         d ON d.date_key         = f.order_placed_date_key
    JOIN project_dw.dim_order_status s ON s.order_status_key = f.order_status_key
    GROUP BY d.full_date, d.year_month, d.day_name, d.day_of_week_number, d.is_weekend
)
SELECT full_date, year_month, day_name, day_of_week_number, is_weekend,
       (orders_placed >= 100)                                                              AS is_full_trading_day,
       orders_placed, orders_completed, orders_cancelled, revenue,
       ROUND(revenue / NULLIF(orders_completed, 0), 2)                                     AS avg_order_value,
       ROUND(100.0 * orders_cancelled / NULLIF(orders_placed, 0), 2)                       AS cancellation_rate_pct,
       on_time_orders, delivered_orders,
       ROUND(100.0 * on_time_orders / NULLIF(delivered_orders, 0), 2)                      AS on_time_pct,
       avg_delivery_minutes,
       ROUND(AVG(revenue) FILTER (WHERE orders_placed >= 100) OVER (ORDER BY full_date ROWS BETWEEN 6 PRECEDING AND CURRENT ROW), 2) AS revenue_7_day_moving_avg
FROM daily
ORDER BY full_date;


-- -------------------------------------------------------------------------------------
-- 5. vw_regional_sales   (supporting; grain: month x region x city x channel)
--    Additive building blocks only (sums and counts) so Power BI can re-aggregate at any level and
--    compute weighted averages in DAX (e.g. on-time % = SUM(on_time_orders) / SUM(delivered_orders)).
-- -------------------------------------------------------------------------------------
CREATE OR REPLACE VIEW project_reporting.vw_regional_sales AS
SELECT d.year_month, l.region, l.city, ch.channel_name, ch.platform_type,
       COUNT(*)                                                                             AS orders_placed,
       COUNT(*) FILTER (WHERE s.status_group = 'Completed')                                 AS orders_completed,
       COUNT(*) FILTER (WHERE f.cancelled_flag = 1)                                         AS orders_cancelled,
       SUM(f.order_subtotal_amount - f.order_discount_amount) FILTER (WHERE s.status_group = 'Completed') AS revenue,
       SUM(f.order_discount_amount) FILTER (WHERE s.status_group = 'Completed')             AS discount_amount,
       SUM(f.order_subtotal_amount - f.order_discount_amount) FILTER (WHERE f.cancelled_flag = 1)         AS lost_revenue,
       SUM(f.delivered_on_time_flag)                                                        AS on_time_orders,
       COUNT(f.delivered_on_time_flag)                                                      AS delivered_orders,
       SUM(f.total_delivery_minutes)                                                        AS delivery_minutes_sum
FROM project_dw.fact_delivery f
JOIN project_dw.dim_date          d  ON d.date_key          = f.order_placed_date_key
JOIN project_dw.dim_location      l  ON l.location_key      = f.dropoff_location_key
JOIN project_dw.dim_order_channel ch ON ch.channel_key      = f.channel_key
JOIN project_dw.dim_order_status  s  ON s.order_status_key  = f.order_status_key
GROUP BY d.year_month, l.region, l.city, ch.channel_name, ch.platform_type;
COMMENT ON VIEW project_reporting.vw_regional_sales IS
    'Additive measures by month x region x city x channel. Region/city come from the drop-off zone; Unknown = unmapped zone.';

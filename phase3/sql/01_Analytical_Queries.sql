-- =====================================================================================
-- DL3004 Final Project - Phase 3  |  01_Analytical_Queries.sql
-- Analytical SQL layer: SUM / AVG / COUNT aggregations, window functions (LAG, RANK, running totals)
-- Database : swiftbite_dw (PostgreSQL)      Source: project_dw star schema (built in Phase 2)
--
-- Business definitions used in every query (from the Phase 1 BRD):
--   * Revenue (Net Sales) = SUM(net_item_amount) of COMPLETED (Delivered) orders only      [rule BR-02]
--   * Order               = one order_id (COUNT DISTINCT when counting from the order-line fact)
--   * Cancelled / Failed orders are kept in the facts and used only for the cancellation analysis
--
-- DATA-COVERAGE WARNING (important for any growth figure):
--   The public order file covers 11-Feb-2022 to 07-Apr-2022 and has gaps (11 calendar days missing).
--   Three dates (19-Feb, 22-Mar, 07-Apr) hold only 12-14 orders: they are after-midnight spill-over of the
--   previous evening, not trading days.  Full trading days (>= 100 orders) are Feb = 8, Mar = 30, Apr = 6.
--   Raw month-over-month growth therefore compares an 8-day month with a 30-day month.  Query A02 shows
--   BOTH the raw growth and the growth in average revenue per FULL trading day, which is the fair
--   comparison.  Use the daily-run-rate figure in management conclusions.
--
-- Run:  psql -d swiftbite_dw -f 01_Analytical_Queries.sql      (every query is independent)
-- =====================================================================================
SET search_path = project_dw, public;


-- -------------------------------------------------------------------------------------
-- A01  Headline KPIs  (SUM, AVG, COUNT)                                  -> Dashboard page 1 KPI cards
-- -------------------------------------------------------------------------------------
SELECT COUNT(*)                                                                   AS orders_placed,
       COUNT(*) FILTER (WHERE s.status_group = 'Completed')                       AS orders_completed,
       COUNT(DISTINCT c.customer_id) FILTER (WHERE c.customer_key > 0)            AS customers,   -- identified customers (excl. guest/Unknown)
       SUM(f.order_subtotal_amount - f.order_discount_amount)
            FILTER (WHERE s.status_group = 'Completed')                           AS revenue,
       ROUND(AVG(f.order_subtotal_amount - f.order_discount_amount)
            FILTER (WHERE s.status_group = 'Completed'), 2)                       AS avg_order_value,
       ROUND(AVG(f.items_count) FILTER (WHERE s.status_group = 'Completed'), 2)   AS avg_items_per_order,
       ROUND(AVG(f.total_delivery_minutes), 2)                                    AS avg_delivery_minutes,
       ROUND(100.0 * SUM(f.delivered_on_time_flag) / COUNT(f.delivered_on_time_flag), 2) AS on_time_pct,
       ROUND(100.0 * SUM(f.cancelled_flag) / COUNT(*), 2)                         AS cancellation_rate_pct
FROM fact_delivery f
JOIN dim_order_status s ON s.order_status_key = f.order_status_key
JOIN dim_customer     c ON c.customer_key     = f.customer_key;


-- -------------------------------------------------------------------------------------
-- A02  MONTHLY REVENUE WITH GROWTH   (required example: Month | Revenue | Growth)
--      growth_pct                = change in total monthly revenue (raw; distorted by partial months)
--      daily_run_rate_growth_pct = change in average revenue per FULL trading day (fair comparison)
--      A full trading day = a day with at least 100 orders (see data-coverage warning above).
-- -------------------------------------------------------------------------------------
WITH daily AS (
    SELECT d.year_month AS month, d.full_date,
           SUM(i.net_item_amount) AS revenue, COUNT(DISTINCT i.order_id) AS orders
    FROM fact_order_item i
    JOIN dim_date         d ON d.date_key         = i.order_date_key
    JOIN dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
    GROUP BY d.year_month, d.full_date
), monthly AS (
    SELECT month,
           SUM(revenue)                                              AS revenue,
           SUM(orders)                                               AS orders,
           COUNT(*) FILTER (WHERE orders >= 100)                     AS full_trading_days,
           SUM(revenue) FILTER (WHERE orders >= 100)                 AS revenue_full_days
    FROM daily
    GROUP BY month
), calc AS (
    SELECT *, ROUND(revenue_full_days / full_trading_days, 2)        AS avg_daily_revenue
    FROM monthly
)
SELECT month,
       revenue,
       ROUND(100.0 * (revenue - LAG(revenue) OVER w) / NULLIF(LAG(revenue) OVER w, 0), 2)                              AS growth_pct,
       full_trading_days,
       avg_daily_revenue,
       ROUND(100.0 * (avg_daily_revenue - LAG(avg_daily_revenue) OVER w) / NULLIF(LAG(avg_daily_revenue) OVER w, 0), 2) AS daily_run_rate_growth_pct,
       orders,
       ROUND(revenue / orders, 2)                                                                                       AS avg_order_value
FROM calc
WINDOW w AS (ORDER BY month)
ORDER BY month;


-- -------------------------------------------------------------------------------------
-- A03  Daily revenue, 7-day moving average and cumulative revenue        -> sales-trend line chart
--      Only FULL trading days (>= 100 orders) are listed; the 3 spill-over dates are excluded from the trend.
--      The moving average spans the last 7 days that have data (the file has gaps).
-- -------------------------------------------------------------------------------------
WITH daily AS (
    SELECT d.full_date, SUM(i.net_item_amount) AS revenue, COUNT(DISTINCT i.order_id) AS orders
    FROM fact_order_item i
    JOIN dim_date         d ON d.date_key         = i.order_date_key
    JOIN dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
    GROUP BY d.full_date
    HAVING COUNT(DISTINCT i.order_id) >= 100
)
SELECT full_date, orders, revenue,
       ROUND(AVG(revenue) OVER (ORDER BY full_date ROWS BETWEEN 6 PRECEDING AND CURRENT ROW), 2) AS revenue_7_day_moving_avg,
       SUM(revenue) OVER (ORDER BY full_date)                                                    AS cumulative_revenue
FROM daily
ORDER BY full_date;


-- -------------------------------------------------------------------------------------
-- A04  Revenue by day of week (average per full trading day, so weekdays with more dates do not dominate)
-- -------------------------------------------------------------------------------------
WITH daily AS (
    SELECT d.full_date, d.day_of_week_number, d.day_name, d.is_weekend, SUM(i.net_item_amount) AS revenue
    FROM fact_order_item i
    JOIN dim_date         d ON d.date_key         = i.order_date_key
    JOIN dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
    GROUP BY d.full_date, d.day_of_week_number, d.day_name, d.is_weekend
    HAVING COUNT(DISTINCT i.order_id) >= 100
)
SELECT day_of_week_number, day_name, is_weekend, COUNT(*) AS days_observed,
       SUM(revenue) AS revenue, ROUND(AVG(revenue), 2) AS avg_revenue_per_day
FROM daily
GROUP BY day_of_week_number, day_name, is_weekend
ORDER BY day_of_week_number;


-- -------------------------------------------------------------------------------------
-- A05  Revenue and order value by day part (lunch / dinner / late night ...)
-- -------------------------------------------------------------------------------------
SELECT t.day_part,
       COUNT(DISTINCT i.order_id)                                         AS orders,
       SUM(i.net_item_amount)                                             AS revenue,
       ROUND(100.0 * SUM(i.net_item_amount) / SUM(SUM(i.net_item_amount)) OVER (), 2) AS revenue_share_pct,
       ROUND(SUM(i.net_item_amount) / COUNT(DISTINCT i.order_id), 2)      AS avg_order_value
FROM fact_order_item i
JOIN dim_time_of_day  t ON t.hour_key         = i.order_hour_key
JOIN dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
GROUP BY t.day_part
ORDER BY revenue DESC;


-- -------------------------------------------------------------------------------------
-- A06  Cuisine -> category revenue with share and rank                    (Q2)
-- -------------------------------------------------------------------------------------
SELECT mi.cuisine_type, mi.item_category,
       SUM(i.quantity)                                                    AS units_sold,
       SUM(i.net_item_amount)                                             AS revenue,
       ROUND(100.0 * SUM(i.net_item_amount) / SUM(SUM(i.net_item_amount)) OVER (), 2) AS revenue_share_pct,
       RANK() OVER (ORDER BY SUM(i.net_item_amount) DESC)                 AS revenue_rank
FROM fact_order_item i
JOIN dim_menu_item    mi ON mi.menu_item_key  = i.menu_item_key
JOIN dim_order_status s  ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
GROUP BY mi.cuisine_type, mi.item_category
ORDER BY revenue_rank
LIMIT 15;


-- -------------------------------------------------------------------------------------
-- A07  Top 10 dishes by revenue                                           (Q2)
-- -------------------------------------------------------------------------------------
SELECT RANK() OVER (ORDER BY SUM(i.net_item_amount) DESC)  AS rank,
       mi.item_name, mi.cuisine_type, mi.item_category,
       SUM(i.quantity)                                     AS units_sold,
       SUM(i.net_item_amount)                              AS revenue,
       ROUND(AVG(i.unit_price), 2)                         AS avg_unit_price
FROM fact_order_item i
JOIN dim_menu_item    mi ON mi.menu_item_key  = i.menu_item_key
JOIN dim_order_status s  ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
GROUP BY mi.item_name, mi.cuisine_type, mi.item_category
ORDER BY rank
LIMIT 10;


-- -------------------------------------------------------------------------------------
-- A08  Region performance: revenue, orders, customers, AOV, share, rank   (Q3)
--      'Unknown' = orders whose drop-off zone could not be mapped (zero coordinates in the public file).
-- -------------------------------------------------------------------------------------
SELECT l.region,
       COUNT(DISTINCT i.order_id)                                         AS orders,
       COUNT(DISTINCT c.customer_id)                                      AS customers,
       SUM(i.net_item_amount)                                             AS revenue,
       ROUND(SUM(i.net_item_amount) / COUNT(DISTINCT i.order_id), 2)      AS avg_order_value,
       ROUND(SUM(i.net_item_amount) / COUNT(DISTINCT c.customer_id), 2)   AS revenue_per_customer,
       ROUND(100.0 * SUM(i.net_item_amount) / SUM(SUM(i.net_item_amount)) OVER (), 2) AS revenue_share_pct,
       RANK() OVER (ORDER BY SUM(i.net_item_amount) DESC)                 AS revenue_rank
FROM fact_order_item i
JOIN dim_location     l ON l.location_key     = i.delivery_location_key
JOIN dim_customer     c ON c.customer_key     = i.customer_key
JOIN dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
GROUP BY l.region
ORDER BY revenue_rank;


-- -------------------------------------------------------------------------------------
-- A09  Order channel and payment method: revenue, orders, AOV
-- -------------------------------------------------------------------------------------
SELECT 'Channel' AS dimension, ch.channel_name AS member,
       COUNT(DISTINCT i.order_id) AS orders, SUM(i.net_item_amount) AS revenue,
       ROUND(SUM(i.net_item_amount) / COUNT(DISTINCT i.order_id), 2) AS avg_order_value
FROM fact_order_item i
JOIN dim_order_channel ch ON ch.channel_key      = i.channel_key
JOIN dim_order_status  s  ON s.order_status_key  = i.order_status_key AND s.status_group = 'Completed'
GROUP BY ch.channel_name
UNION ALL
SELECT 'Payment', p.payment_method_name,
       COUNT(DISTINCT i.order_id), SUM(i.net_item_amount),
       ROUND(SUM(i.net_item_amount) / COUNT(DISTINCT i.order_id), 2)
FROM fact_order_item i
JOIN dim_payment_method p ON p.payment_method_key = i.payment_method_key
JOIN dim_order_status   s ON s.order_status_key   = i.order_status_key AND s.status_group = 'Completed'
GROUP BY p.payment_method_name
ORDER BY dimension, revenue DESC;


-- -------------------------------------------------------------------------------------
-- A10  Customer segmentation: customers, orders, revenue, spend per customer   (Q7, Q8)
--      Segment is the version that applied when the order was placed (SCD Type 2 pay-off).
--      The 'Unknown' row = guest checkouts with no customer profile; it is kept so totals reconcile with A01.
-- -------------------------------------------------------------------------------------
SELECT c.customer_segment,
       COUNT(DISTINCT c.customer_id) FILTER (WHERE c.customer_key > 0)    AS customers,
       COUNT(DISTINCT f.order_id)                                         AS orders,
       SUM(f.order_subtotal_amount - f.order_discount_amount)             AS revenue,
       ROUND(SUM(f.order_subtotal_amount - f.order_discount_amount) / COUNT(DISTINCT f.order_id), 2)      AS avg_order_value,
       ROUND(COUNT(DISTINCT f.order_id)::numeric / NULLIF(COUNT(DISTINCT c.customer_id) FILTER (WHERE c.customer_key > 0), 0), 2)                     AS orders_per_customer,
       ROUND(SUM(f.order_subtotal_amount - f.order_discount_amount) / NULLIF(COUNT(DISTINCT c.customer_id) FILTER (WHERE c.customer_key > 0), 0), 2)   AS revenue_per_customer,
       ROUND(100.0 * SUM(f.order_subtotal_amount - f.order_discount_amount) / SUM(SUM(f.order_subtotal_amount - f.order_discount_amount)) OVER (), 2) AS revenue_share_pct
FROM fact_delivery f
JOIN dim_customer     c ON c.customer_key     = f.customer_key
JOIN dim_order_status s ON s.order_status_key = f.order_status_key AND s.status_group = 'Completed'
GROUP BY c.customer_segment
ORDER BY revenue DESC;


-- -------------------------------------------------------------------------------------
-- A11  Top 10 restaurants: revenue, commission, orders, rating                    (Q4)
--      Restaurants have Type 2 history, so group on the business key and show the CURRENT name.
-- -------------------------------------------------------------------------------------
WITH sales AS (
    SELECT r.restaurant_id, SUM(i.net_item_amount) AS revenue, SUM(i.platform_commission_amount) AS commission,
           COUNT(DISTINCT i.order_id) AS orders
    FROM fact_order_item i
    JOIN dim_restaurant   r ON r.restaurant_key   = i.restaurant_key
    JOIN dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
    GROUP BY r.restaurant_id
), rating AS (
    SELECT r.restaurant_id, ROUND(AVG(f.customer_rating), 2) AS avg_rating
    FROM fact_delivery f JOIN dim_restaurant r ON r.restaurant_key = f.restaurant_key
    GROUP BY r.restaurant_id
)
SELECT RANK() OVER (ORDER BY s.revenue DESC) AS rank, cur.restaurant_id, cur.restaurant_name, cur.city,
       cur.partner_tier, s.orders, s.revenue, s.commission, g.avg_rating
FROM sales s
JOIN dim_restaurant cur ON cur.restaurant_id = s.restaurant_id AND cur.is_current
LEFT JOIN rating g ON g.restaurant_id = s.restaurant_id
ORDER BY rank
LIMIT 10;


-- -------------------------------------------------------------------------------------
-- A12  Delivery performance by day part and vehicle type                           (Q9)
--      AVG delivery time, on-time %, average distance for delivered orders
-- -------------------------------------------------------------------------------------
SELECT t.day_part, k.vehicle_type,
       COUNT(*)                                                           AS delivered_orders,
       ROUND(AVG(f.total_delivery_minutes), 2)                            AS avg_delivery_minutes,
       ROUND(100.0 * SUM(f.delivered_on_time_flag) / COUNT(*), 2)         AS on_time_pct,
       ROUND(AVG(f.delivery_distance_km), 2)                              AS avg_distance_km
FROM fact_delivery f
JOIN dim_time_of_day  t ON t.hour_key         = f.order_placed_hour_key
JOIN dim_courier      k ON k.courier_key      = f.courier_key
JOIN dim_order_status s ON s.order_status_key = f.order_status_key AND s.status_group = 'Completed'
GROUP BY t.day_part, k.vehicle_type
HAVING COUNT(*) >= 100
ORDER BY on_time_pct;


-- -------------------------------------------------------------------------------------
-- A13  Cancellations by reason with lost revenue                                   (Q11)
--      Lost revenue = food value of order lines whose order was cancelled or failed.
-- -------------------------------------------------------------------------------------
WITH lost AS (
    SELECT fd.cancellation_reason_key, SUM(i.net_item_amount) AS lost_revenue
    FROM fact_order_item i
    JOIN fact_delivery    fd ON fd.order_id = i.order_id
    JOIN dim_order_status s  ON s.order_status_key = i.order_status_key AND s.status_group IN ('Cancelled', 'Failed')
    GROUP BY fd.cancellation_reason_key
), cnt AS (
    SELECT cancellation_reason_key, SUM(cancelled_flag) AS cancelled_orders, SUM(refund_amount) AS refunds
    FROM fact_delivery GROUP BY cancellation_reason_key
)
SELECT r.reason_category, r.reason_name, r.is_preventable, c.cancelled_orders,
       ROUND(100.0 * c.cancelled_orders / (SELECT COUNT(*) FROM fact_delivery), 2)            AS pct_of_all_orders,
       ROUND(100.0 * c.cancelled_orders / SUM(c.cancelled_orders) OVER (), 2)                 AS pct_of_cancellations,
       l.lost_revenue, c.refunds
FROM cnt c
JOIN dim_cancellation_reason r ON r.cancellation_reason_key = c.cancellation_reason_key
LEFT JOIN lost l ON l.cancellation_reason_key = c.cancellation_reason_key
WHERE c.cancelled_orders > 0
ORDER BY c.cancelled_orders DESC;


-- -------------------------------------------------------------------------------------
-- A14  Promotion vs non-promotion orders                                            (Q12)
-- -------------------------------------------------------------------------------------
SELECT CASE WHEN f.promotion_key > 0 THEN 'Promotion order' ELSE 'No promotion' END AS order_type,
       COUNT(*)                                                            AS orders,
       SUM(f.order_subtotal_amount)                                        AS gross_food_value,
       SUM(f.order_discount_amount)                                        AS discount_given,
       ROUND(100.0 * SUM(f.order_discount_amount) / SUM(f.order_subtotal_amount), 2)  AS discount_pct_of_gross,
       ROUND(AVG(f.order_subtotal_amount - f.order_discount_amount), 2)    AS avg_net_order_value,
       ROUND(AVG(f.customer_rating), 2)                                    AS avg_rating
FROM fact_delivery f
JOIN dim_order_status s ON s.order_status_key = f.order_status_key AND s.status_group = 'Completed'
GROUP BY 1
ORDER BY 1;


-- -------------------------------------------------------------------------------------
-- A15  Pareto / ABC analysis of dishes: which dishes make 80% of revenue?
--      Window functions: running SUM() over a revenue-ordered list.
-- -------------------------------------------------------------------------------------
WITH item AS (
    SELECT mi.item_name, mi.cuisine_type, SUM(i.net_item_amount) AS revenue
    FROM fact_order_item i
    JOIN dim_menu_item    mi ON mi.menu_item_key  = i.menu_item_key
    JOIN dim_order_status s  ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
    GROUP BY mi.item_name, mi.cuisine_type
), cum AS (
    SELECT item_name, cuisine_type, revenue,
           SUM(revenue) OVER (ORDER BY revenue DESC, item_name) / SUM(revenue) OVER () AS cum_share,
           ROW_NUMBER() OVER (ORDER BY revenue DESC, item_name)                         AS item_rank
    FROM item
)
SELECT CASE WHEN cum_share <= 0.80 THEN 'A (first 80% of revenue)'
            WHEN cum_share <= 0.95 THEN 'B (next 15%)' ELSE 'C (last 5%)' END AS abc_class,
       COUNT(*) AS dishes, SUM(revenue) AS revenue,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1) AS pct_of_dishes
FROM cum
GROUP BY 1
ORDER BY 1;


-- -------------------------------------------------------------------------------------
-- A16  Restaurant availability vs cancellations (periodic snapshot fact)           (Q6)
-- -------------------------------------------------------------------------------------
SELECT CASE WHEN avail_pct >= 95 THEN '1. 95%+ online'
            WHEN avail_pct >= 85 THEN '2. 85-95% online'
            WHEN avail_pct >= 75 THEN '3. 75-85% online' ELSE '4. below 75% online' END AS availability_band,
       COUNT(*)                                                AS restaurants,
       SUM(received)                                           AS orders_received,
       SUM(cancelled)                                          AS orders_cancelled,
       ROUND(100.0 * SUM(cancelled) / NULLIF(SUM(received), 0), 2) AS cancel_rate_pct
FROM (
    SELECT r.restaurant_id,
           100.0 * SUM(s.online_minutes) / NULLIF(SUM(s.scheduled_open_minutes), 0) AS avail_pct,
           SUM(s.orders_received_count) AS received, SUM(s.orders_cancelled_count) AS cancelled
    FROM fact_restaurant_daily_snapshot s
    JOIN dim_restaurant r ON r.restaurant_key = s.restaurant_key
    GROUP BY r.restaurant_id
) x
GROUP BY 1
ORDER BY 1;

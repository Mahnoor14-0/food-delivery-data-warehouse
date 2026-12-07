-- =====================================================================================
-- DL3004 Final Project - Phase 3  |  02_OLAP_Queries.sql
-- OLAP layer: ROLLUP (hierarchical subtotals), CUBE (all combinations), GROUPING SETS, pivot
-- Database : swiftbite_dw (PostgreSQL)      Source: project_dw star schema
--
-- Brief example hierarchy "Region > Category > Product" is mapped to this business as
--        Region (state)  >  Cuisine (category)  >  Dish (product)
-- Revenue = SUM(net_item_amount) of Completed orders (rule BR-02).
--
-- How to read the output of ROLLUP / CUBE:
--   * A subtotal row shows the label 'ALL ...' in the column that was rolled up.
--   * GROUPING(col) = 1 marks a rolled-up column; the 'row_type' column translates it into words.
--     (A plain NULL test would be wrong: a real member can also be NULL, GROUPING() cannot be fooled.)
-- Run:  psql -d swiftbite_dw -f 02_OLAP_Queries.sql
-- =====================================================================================
SET search_path = project_dw, public;


-- -------------------------------------------------------------------------------------
-- R01  ROLLUP  Region > Cuisine                                  (Category Total, Region Total, Grand Total)
--      Rows:  Cuisine revenue | 'ALL cuisines' = region total | 'ALL regions' = grand total
-- -------------------------------------------------------------------------------------
SELECT CASE WHEN GROUPING(l.region)       = 1 THEN 'ALL regions'  ELSE l.region       END AS region,
       CASE WHEN GROUPING(mi.cuisine_type) = 1 THEN 'ALL cuisines' ELSE mi.cuisine_type END AS cuisine,
       CASE WHEN GROUPING(l.region) = 1       THEN 'Grand total'
            WHEN GROUPING(mi.cuisine_type) = 1 THEN 'Region total'
            ELSE 'Cuisine revenue' END                                         AS row_type,
       SUM(i.net_item_amount)                                                  AS revenue,
       COUNT(DISTINCT i.order_id)                                              AS orders
FROM fact_order_item i
JOIN dim_location     l  ON l.location_key     = i.delivery_location_key
JOIN dim_menu_item    mi ON mi.menu_item_key   = i.menu_item_key
JOIN dim_order_status s  ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
GROUP BY ROLLUP (l.region, mi.cuisine_type)
ORDER BY GROUPING(l.region), l.region, GROUPING(mi.cuisine_type), SUM(i.net_item_amount) DESC;


-- -------------------------------------------------------------------------------------
-- R02  ROLLUP  Region > Cuisine > Dish   (the full three-level hierarchy of the brief)
--      Output: Dish revenue, Cuisine total, Region total, Grand total.
--      To keep the output readable the example is limited to the TWO regions with the highest revenue;
--      remove the WHERE ... IN (...) line to run it for all regions.  Totals are correct for the regions shown.
-- -------------------------------------------------------------------------------------
WITH top_regions AS (
    SELECT l.region
    FROM fact_order_item i
    JOIN dim_location     l ON l.location_key     = i.delivery_location_key
    JOIN dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
    WHERE l.region <> 'Unknown'
    GROUP BY l.region ORDER BY SUM(i.net_item_amount) DESC LIMIT 2
)
SELECT CASE WHEN GROUPING(l.region)         = 1 THEN 'ALL regions'  ELSE l.region         END AS region,
       CASE WHEN GROUPING(mi.cuisine_type)  = 1 THEN 'ALL cuisines' ELSE mi.cuisine_type  END AS cuisine,
       CASE WHEN GROUPING(mi.item_name)     = 1 THEN 'ALL dishes'   ELSE mi.item_name     END AS dish,
       CASE WHEN GROUPING(l.region) = 1         THEN 'Grand total'
            WHEN GROUPING(mi.cuisine_type) = 1  THEN 'Region total'
            WHEN GROUPING(mi.item_name) = 1     THEN 'Cuisine total'
            ELSE 'Dish revenue' END                                            AS row_type,
       SUM(i.net_item_amount)                                                  AS revenue,
       SUM(i.quantity)                                                         AS units_sold
FROM fact_order_item i
JOIN dim_location     l  ON l.location_key     = i.delivery_location_key
JOIN dim_menu_item    mi ON mi.menu_item_key   = i.menu_item_key
JOIN dim_order_status s  ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
WHERE l.region IN (SELECT region FROM top_regions)
GROUP BY ROLLUP (l.region, mi.cuisine_type, mi.item_name)
ORDER BY GROUPING(l.region), l.region, GROUPING(mi.cuisine_type), mi.cuisine_type, GROUPING(mi.item_name), SUM(i.net_item_amount) DESC;


-- -------------------------------------------------------------------------------------
-- R03  ROLLUP  Region > City > Zone   (geography drill-down)         Q3
--      Shown for the top region only.  Each level's subtotal equals the sum of the rows below it.
-- -------------------------------------------------------------------------------------
WITH top_region AS (
    SELECT l.region
    FROM fact_order_item i
    JOIN dim_location     l ON l.location_key     = i.delivery_location_key
    JOIN dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
    WHERE l.region <> 'Unknown'
    GROUP BY l.region ORDER BY SUM(i.net_item_amount) DESC LIMIT 1
)
SELECT CASE WHEN GROUPING(l.region)    = 1 THEN 'ALL regions' ELSE l.region    END AS region,
       CASE WHEN GROUPING(l.city)      = 1 THEN 'ALL cities'  ELSE l.city      END AS city,
       CASE WHEN GROUPING(l.zone_name) = 1 THEN 'ALL zones'   ELSE l.zone_name END AS zone,
       CASE WHEN GROUPING(l.region) = 1    THEN 'Grand total'
            WHEN GROUPING(l.city) = 1      THEN 'Region total'
            WHEN GROUPING(l.zone_name) = 1 THEN 'City total'
            ELSE 'Zone' END                                                    AS row_type,
       SUM(i.net_item_amount)                                                  AS revenue,
       COUNT(DISTINCT i.order_id)                                              AS orders
FROM fact_order_item i
JOIN dim_location     l ON l.location_key     = i.delivery_location_key
JOIN dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
WHERE l.region IN (SELECT region FROM top_region)
GROUP BY ROLLUP (l.region, l.city, l.zone_name)
ORDER BY GROUPING(l.region), l.region, GROUPING(l.city), l.city, GROUPING(l.zone_name), SUM(i.net_item_amount) DESC;


-- -------------------------------------------------------------------------------------
-- R04  ROLLUP  Time hierarchy: Month > Day                        (time drill-down for the sales trend)
--      Only full trading days (>= 100 orders) are shown at day level; month and grand totals are still correct
--      for the days shown.
-- -------------------------------------------------------------------------------------
WITH day_rev AS (
    SELECT d.year_month, d.full_date, SUM(i.net_item_amount) AS revenue, COUNT(DISTINCT i.order_id) AS orders
    FROM fact_order_item i
    JOIN dim_date         d ON d.date_key         = i.order_date_key
    JOIN dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
    GROUP BY d.year_month, d.full_date
    HAVING COUNT(DISTINCT i.order_id) >= 100
)
SELECT CASE WHEN GROUPING(year_month) = 1 THEN 'ALL months' ELSE year_month END               AS month,
       CASE WHEN GROUPING(full_date)  = 1 THEN 'ALL days'   ELSE full_date::text END           AS day,
       CASE WHEN GROUPING(year_month) = 1 THEN 'Grand total'
            WHEN GROUPING(full_date)  = 1 THEN 'Month total' ELSE 'Day' END                    AS row_type,
       SUM(revenue) AS revenue, SUM(orders) AS orders
FROM day_rev
GROUP BY ROLLUP (year_month, full_date)
ORDER BY GROUPING(year_month), year_month, GROUPING(full_date), full_date;


-- -------------------------------------------------------------------------------------
-- R05  CUBE  Region x Channel                                      (required example)
--      CUBE returns EVERY combination: region x channel, region only, channel only, grand total.
-- -------------------------------------------------------------------------------------
SELECT CASE WHEN GROUPING(l.region)       = 1 THEN 'ALL regions'  ELSE l.region       END AS region,
       CASE WHEN GROUPING(ch.channel_name) = 1 THEN 'ALL channels' ELSE ch.channel_name END AS channel,
       CASE WHEN GROUPING(l.region) = 1 AND GROUPING(ch.channel_name) = 1 THEN 'Grand total'
            WHEN GROUPING(ch.channel_name) = 1 THEN 'Region total (all channels)'
            WHEN GROUPING(l.region) = 1        THEN 'Channel total (all regions)'
            ELSE 'Region x Channel' END                                         AS row_type,
       SUM(i.net_item_amount)                                                   AS revenue,
       COUNT(DISTINCT i.order_id)                                               AS orders,
       ROUND(SUM(i.net_item_amount) / COUNT(DISTINCT i.order_id), 2)            AS avg_order_value
FROM fact_order_item i
JOIN dim_location      l  ON l.location_key     = i.delivery_location_key
JOIN dim_order_channel ch ON ch.channel_key     = i.channel_key
JOIN dim_order_status  s  ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
GROUP BY CUBE (l.region, ch.channel_name)
ORDER BY GROUPING(l.region) , l.region, GROUPING(ch.channel_name), SUM(i.net_item_amount) DESC;


-- -------------------------------------------------------------------------------------
-- R06  CUBE  Day part x Payment type                              (all 4 grouping combinations)
--      Uses the order-grain fact: completed revenue, value lost to cancellations, cancellation rate.
--      Reading guide:  both columns filled = detail | 'ALL payments' = day-part total |
--                      'ALL day parts' = payment total | both 'ALL' = grand total
-- -------------------------------------------------------------------------------------
SELECT CASE WHEN GROUPING(t.day_part)     = 1 THEN 'ALL day parts' ELSE t.day_part     END AS day_part,
       CASE WHEN GROUPING(p.payment_type) = 1 THEN 'ALL payments'  ELSE p.payment_type END AS payment_type,
       COUNT(*)                                                                         AS orders_placed,
       SUM(f.order_subtotal_amount - f.order_discount_amount) FILTER (WHERE s.status_group = 'Completed')              AS revenue,
       SUM(f.order_subtotal_amount - f.order_discount_amount) FILTER (WHERE s.status_group IN ('Cancelled', 'Failed')) AS value_lost_to_cancellations,
       ROUND(100.0 * SUM(f.cancelled_flag) / COUNT(*), 2)                               AS cancellation_rate_pct
FROM fact_delivery f
JOIN dim_time_of_day    t ON t.hour_key           = f.order_placed_hour_key
JOIN dim_payment_method p ON p.payment_method_key = f.payment_method_key
JOIN dim_order_status   s ON s.order_status_key   = f.order_status_key
GROUP BY CUBE (t.day_part, p.payment_type)
ORDER BY GROUPING(t.day_part), t.day_part, GROUPING(p.payment_type), p.payment_type;


-- -------------------------------------------------------------------------------------
-- R07  GROUPING SETS  - choose exactly the subtotals you need (cheaper than a full CUBE)
--      Three reports in ONE scan: (region, cuisine) | (channel, payment) | grand total.
-- -------------------------------------------------------------------------------------
SELECT l.region, mi.cuisine_type, ch.channel_name, p.payment_type,
       CASE GROUPING(l.region, mi.cuisine_type, ch.channel_name, p.payment_type)
            WHEN 3  THEN 'region + cuisine'      -- channel, payment rolled up  (binary 0011)
            WHEN 12 THEN 'channel + payment'     -- region, cuisine rolled up    (binary 1100)
            WHEN 15 THEN 'grand total' END                                       AS grouping_set,
       SUM(i.net_item_amount) AS revenue
FROM fact_order_item i
JOIN dim_location       l  ON l.location_key       = i.delivery_location_key
JOIN dim_menu_item      mi ON mi.menu_item_key     = i.menu_item_key
JOIN dim_order_channel  ch ON ch.channel_key       = i.channel_key
JOIN dim_payment_method p  ON p.payment_method_key = i.payment_method_key
JOIN dim_order_status   s  ON s.order_status_key   = i.order_status_key AND s.status_group = 'Completed'
GROUP BY GROUPING SETS ((l.region, mi.cuisine_type), (ch.channel_name, p.payment_type), ())
ORDER BY 5, 6 DESC
LIMIT 40;


-- -------------------------------------------------------------------------------------
-- R08  Pivot (cross-tab) Region x Channel with conditional aggregation   -> feeds a Power BI matrix visual
--      FILTER (WHERE ...) turns each channel into its own column; the last column is the row total.
-- -------------------------------------------------------------------------------------
SELECT l.region,
       SUM(i.net_item_amount) FILTER (WHERE ch.channel_name = 'Android App') AS android_app,
       SUM(i.net_item_amount) FILTER (WHERE ch.channel_name = 'iOS App')     AS ios_app,
       SUM(i.net_item_amount) FILTER (WHERE ch.channel_name = 'Website')     AS website,
       SUM(i.net_item_amount) FILTER (WHERE ch.channel_name = 'Call Center') AS call_center,
       SUM(i.net_item_amount)                                                AS total_revenue,
       ROUND(100.0 * SUM(i.net_item_amount) FILTER (WHERE ch.channel_name IN ('Android App', 'iOS App')) / SUM(i.net_item_amount), 1) AS mobile_app_share_pct
FROM fact_order_item i
JOIN dim_location      l  ON l.location_key     = i.delivery_location_key
JOIN dim_order_channel ch ON ch.channel_key     = i.channel_key
JOIN dim_order_status  s  ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
GROUP BY l.region
ORDER BY total_revenue DESC;


-- -------------------------------------------------------------------------------------
-- R09  Verification: a ROLLUP grand total must equal the plain total (run after R01/R02 to prove correctness)
-- -------------------------------------------------------------------------------------
SELECT (SELECT SUM(i.net_item_amount) FROM fact_order_item i JOIN dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed') AS plain_total,
       (SELECT SUM(revenue) FROM (
            SELECT SUM(i.net_item_amount) AS revenue, GROUPING(l.region) AS g
            FROM fact_order_item i
            JOIN dim_location     l ON l.location_key     = i.delivery_location_key
            JOIN dim_menu_item    mi ON mi.menu_item_key  = i.menu_item_key
            JOIN dim_order_status s ON s.order_status_key = i.order_status_key AND s.status_group = 'Completed'
            GROUP BY ROLLUP (l.region, mi.cuisine_type)) x WHERE g = 1)                                                    AS rollup_grand_total;

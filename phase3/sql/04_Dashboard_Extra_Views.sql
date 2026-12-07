-- =====================================================================================
-- DL3004 Final Project - Phase 3  |  04_Dashboard_Extra_Views.sql
-- Three extra views for Power BI page 3 (Decision page). They are the A13, A16 and A12 queries of
-- 01_Analytical_Queries.sql saved as views, as described in PowerBI_Dashboard_Build_Guide.pdf.
-- Run AFTER 03_Reporting_Views.sql.
-- =====================================================================================
SET search_path = project_reporting, project_dw, public;

-- Cancellations by reason with lost revenue (A13)
CREATE OR REPLACE VIEW project_reporting.vw_cancellation_reasons AS
WITH lost AS (
    SELECT fd.cancellation_reason_key, SUM(i.net_item_amount) AS lost_revenue
    FROM project_dw.fact_order_item i
    JOIN project_dw.fact_delivery    fd ON fd.order_id = i.order_id
    JOIN project_dw.dim_order_status s  ON s.order_status_key = i.order_status_key AND s.status_group IN ('Cancelled', 'Failed')
    GROUP BY fd.cancellation_reason_key
), cnt AS (
    SELECT cancellation_reason_key, SUM(cancelled_flag) AS cancelled_orders, SUM(refund_amount) AS refunds
    FROM project_dw.fact_delivery GROUP BY cancellation_reason_key
)
SELECT r.reason_category, r.reason_name, r.is_preventable, c.cancelled_orders,
       ROUND(100.0 * c.cancelled_orders / (SELECT COUNT(*) FROM project_dw.fact_delivery), 2) AS pct_of_all_orders,
       ROUND(100.0 * c.cancelled_orders / SUM(c.cancelled_orders) OVER (), 2)                 AS pct_of_cancellations,
       l.lost_revenue, c.refunds
FROM cnt c
JOIN project_dw.dim_cancellation_reason r ON r.cancellation_reason_key = c.cancellation_reason_key
LEFT JOIN lost l ON l.cancellation_reason_key = c.cancellation_reason_key
WHERE c.cancelled_orders > 0;

-- Restaurant availability band vs cancellation rate (A16)
CREATE OR REPLACE VIEW project_reporting.vw_availability_cancellation AS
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
    FROM project_dw.fact_restaurant_daily_snapshot s
    JOIN project_dw.dim_restaurant r ON r.restaurant_key = s.restaurant_key
    GROUP BY r.restaurant_id
) x
GROUP BY 1;

-- Delivery performance by day part and vehicle (A12, without the >=100 filter so Power BI can filter itself)
CREATE OR REPLACE VIEW project_reporting.vw_delivery_daypart AS
SELECT t.day_part, k.vehicle_type,
       COUNT(*)                                                    AS delivered_orders,
       SUM(f.delivered_on_time_flag)                               AS on_time_orders,
       ROUND(AVG(f.total_delivery_minutes), 2)                     AS avg_delivery_minutes,
       ROUND(100.0 * SUM(f.delivered_on_time_flag) / COUNT(*), 2)  AS on_time_pct,
       ROUND(AVG(f.delivery_distance_km), 2)                       AS avg_distance_km
FROM project_dw.fact_delivery f
JOIN project_dw.dim_time_of_day  t ON t.hour_key         = f.order_placed_hour_key
JOIN project_dw.dim_courier      k ON k.courier_key      = f.courier_key
JOIN project_dw.dim_order_status s ON s.order_status_key = f.order_status_key AND s.status_group = 'Completed'
GROUP BY t.day_part, k.vehicle_type;

SELECT 'vw_cancellation_reasons' v, count(*) FROM project_reporting.vw_cancellation_reasons
UNION ALL SELECT 'vw_availability_cancellation', count(*) FROM project_reporting.vw_availability_cancellation
UNION ALL SELECT 'vw_delivery_daypart', count(*) FROM project_reporting.vw_delivery_daypart;

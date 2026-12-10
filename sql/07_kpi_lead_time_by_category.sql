-- =============================================================================
-- KPI 2: Average lead time by material category
--   Lead time = order date -> last goods receipt (days).
--   Compared with the standard (planned) lead time on the material master,
--   because a planned lead time that is too short drives stock-outs at the plant.
-- =============================================================================
WITH line_lead AS (
    SELECT
        m.material_category,
        m.std_lead_days,
        f.lead_time_days,
        f.days_late
    FROM fact_purchase_order_line f
    JOIN dim_material m ON m.material_key = f.material_key
),
by_category AS (
    SELECT
        material_category,
        COUNT(*)                                   AS po_lines,
        ROUND(AVG(std_lead_days), 1)               AS planned_lead_days,
        ROUND(AVG(lead_time_days), 1)              AS avg_actual_lead_days,
        ROUND(quantile_cont(lead_time_days, 0.9), 1) AS p90_lead_days,   -- the "bad case" planners buffer for
        ROUND(AVG(CASE WHEN days_late > 0 THEN days_late END), 1) AS avg_days_late_when_late
    FROM line_lead
    GROUP BY material_category
)
SELECT
    *,
    ROUND(avg_actual_lead_days - planned_lead_days, 1)                 AS gap_vs_plan_days,
    -- window: rank categories from slowest to fastest
    DENSE_RANK() OVER (ORDER BY avg_actual_lead_days DESC)             AS slowest_rank
FROM by_category
ORDER BY slowest_rank;

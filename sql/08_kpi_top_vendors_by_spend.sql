-- =============================================================================
-- KPI 3: Top 3 vendors by spend in each material category (DENSE_RANK)
--   DENSE_RANK (not ROW_NUMBER) so tied vendors share a rank and nobody is
--   silently dropped; (not RANK) so the next rank after a tie is not skipped.
--   Spend is counted at the GOLDEN vendor: without the dedup in step 02,
--   "ABC Valves Inc." and "ABC Valves Inc" would compete against each other.
-- =============================================================================
WITH spend AS (
    SELECT
        m.material_category,
        v.vendor_id,
        SUM(f.line_amount) AS spend
    FROM fact_purchase_order_line f
    JOIN dim_material m ON m.material_key = f.material_key
    JOIN dim_vendor   v ON v.vendor_sk    = f.vendor_sk
    GROUP BY ALL
),
ranked AS (
    SELECT
        material_category,
        vendor_id,
        spend,
        DENSE_RANK() OVER (PARTITION BY material_category ORDER BY spend DESC)        AS spend_rank,
        -- share of the category's total spend (window SUM over the partition)
        ROUND(100.0 * spend / SUM(spend) OVER (PARTITION BY material_category), 1)   AS pct_of_category
    FROM spend
)
SELECT
    r.material_category,
    r.spend_rank,
    r.vendor_id,
    cur.vendor_name,
    printf('%,.0f', r.spend) AS spend_cad,
    r.pct_of_category
FROM ranked r
JOIN dim_vendor cur ON cur.vendor_id = r.vendor_id AND cur.is_current
WHERE r.spend_rank <= 3
ORDER BY r.material_category, r.spend_rank;

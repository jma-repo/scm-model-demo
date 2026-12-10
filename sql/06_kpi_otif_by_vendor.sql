-- =============================================================================
-- KPI 1: OTIF % (On-Time In-Full) by vendor
--   On time = LAST goods receipt on or before the promised date
--   In full = total quantity received >= quantity ordered
--   OTIF    = both true. Measured per PO line (the fact grain).
-- Vendors are reported at the GOLDEN level: the duplicates' lines roll up here.
-- =============================================================================
WITH line_flags AS (
    SELECT
        d.vendor_id,
        f.is_on_time,
        f.is_in_full,
        (f.is_on_time AND f.is_in_full) AS is_otif
    FROM fact_purchase_order_line f
    JOIN dim_vendor d ON d.vendor_sk = f.vendor_sk     -- any version -> natural key
),
by_vendor AS (
    SELECT
        vendor_id,
        COUNT(*)                                              AS po_lines,
        ROUND(100.0 * AVG(CASE WHEN is_on_time THEN 1 ELSE 0 END), 1) AS on_time_pct,
        ROUND(100.0 * AVG(CASE WHEN is_in_full THEN 1 ELSE 0 END), 1) AS in_full_pct,
        ROUND(100.0 * AVG(CASE WHEN is_otif    THEN 1 ELSE 0 END), 1) AS otif_pct
    FROM line_flags
    GROUP BY vendor_id
)
SELECT
    RANK() OVER (ORDER BY b.otif_pct ASC)                    AS worst_rank,   -- 1 = worst performer
    b.vendor_id,
    cur.vendor_name,
    cur.tier                                                 AS current_tier,
    b.po_lines,
    b.on_time_pct,
    b.in_full_pct,
    b.otif_pct,
    -- window over the whole result: how far each vendor is from the network average
    ROUND(b.otif_pct - AVG(b.otif_pct) OVER (), 1)           AS vs_avg_pts
FROM by_vendor b
JOIN dim_vendor cur ON cur.vendor_id = b.vendor_id AND cur.is_current
ORDER BY worst_rank, b.vendor_id;

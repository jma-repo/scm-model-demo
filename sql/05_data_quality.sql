-- =============================================================================
-- 05_data_quality.sql  -- data quality checks on the star schema
-- Each check returns the number of VIOLATING rows. 0 = PASS.
-- LEFT JOIN ... WHERE dim.key IS NULL is the standard "orphan foreign key" test.
-- =============================================================================
WITH checks AS (

    -- 1. Primary keys must be unique ----------------------------------------
    SELECT 'PK unique: fact (po_number, po_line)' AS check_name,
           (SELECT COUNT(*) FROM (SELECT po_number, po_line FROM fact_purchase_order_line
                                  GROUP BY ALL HAVING COUNT(*) > 1)) AS violations
    UNION ALL
    SELECT 'PK unique: dim_vendor.vendor_sk',
           (SELECT COUNT(*) - COUNT(DISTINCT vendor_sk) FROM dim_vendor)
    UNION ALL
    SELECT 'PK unique: dim_material.material_key',
           (SELECT COUNT(*) - COUNT(DISTINCT material_key) FROM dim_material)
    UNION ALL
    SELECT 'PK unique: dim_plant.plant_key',
           (SELECT COUNT(*) - COUNT(DISTINCT plant_key) FROM dim_plant)
    UNION ALL
    SELECT 'PK unique: dim_date.date_key',
           (SELECT COUNT(*) - COUNT(DISTINCT date_key) FROM dim_date)

    -- 2. SCD2 integrity: exactly one current row per vendor, no overlapping windows
    UNION ALL
    SELECT 'SCD2: exactly one is_current row per vendor',
           (SELECT COUNT(*) FROM (SELECT vendor_id FROM dim_vendor GROUP BY vendor_id
                                  HAVING SUM(CASE WHEN is_current THEN 1 ELSE 0 END) <> 1))
    UNION ALL
    SELECT 'SCD2: no overlapping validity windows',
           (SELECT COUNT(*) FROM dim_vendor a JOIN dim_vendor b
               ON a.vendor_id = b.vendor_id AND a.vendor_sk < b.vendor_sk
              AND a.effective_from <= b.effective_to AND b.effective_from <= a.effective_to)

    -- 3. No orphan foreign keys (every fact key must find its dimension row) -
    UNION ALL
    SELECT 'FK: fact.vendor_sk -> dim_vendor',
           (SELECT COUNT(*) FROM fact_purchase_order_line f
              LEFT JOIN dim_vendor d USING (vendor_sk) WHERE d.vendor_sk IS NULL)
    UNION ALL
    SELECT 'FK: fact.material_key -> dim_material',
           (SELECT COUNT(*) FROM fact_purchase_order_line f
              LEFT JOIN dim_material d USING (material_key) WHERE d.material_key IS NULL)
    UNION ALL
    SELECT 'FK: fact.plant_key -> dim_plant',
           (SELECT COUNT(*) FROM fact_purchase_order_line f
              LEFT JOIN dim_plant d USING (plant_key) WHERE d.plant_key IS NULL)
    UNION ALL
    SELECT 'FK: fact.order/promised/receipt_date_key -> dim_date',
           (SELECT COUNT(*) FROM fact_purchase_order_line f
              LEFT JOIN dim_date o ON o.date_key = f.order_date_key
              LEFT JOIN dim_date p ON p.date_key = f.promised_date_key
              LEFT JOIN dim_date r ON r.date_key = f.receipt_date_key
             WHERE o.date_key IS NULL OR p.date_key IS NULL OR r.date_key IS NULL)

    -- 4. Business rules --------------------------------------------------------
    UNION ALL
    SELECT 'No negative amounts / quantities / prices',
           (SELECT COUNT(*) FROM fact_purchase_order_line
             WHERE line_amount < 0 OR quantity_ordered < 0 OR unit_price < 0
                OR invoice_amount < 0 OR quantity_received < 0)
    UNION ALL
    SELECT 'Row count: fact = raw PO lines (no fan-out / no loss)',
           (SELECT ABS((SELECT COUNT(*) FROM fact_purchase_order_line)
                     - (SELECT COUNT(*) FROM raw_po_line)))
)
SELECT
    check_name,
    violations,
    CASE WHEN violations = 0 THEN 'PASS' ELSE 'FAIL' END AS result
FROM checks;

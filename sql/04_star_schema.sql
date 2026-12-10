-- =============================================================================
-- 04_star_schema.sql  -- "GOLD" layer: star schema
--
--   Fact_PurchaseOrderLine   GRAIN = one row per PO line (po_number + po_line)
--   Dim_Vendor  (SCD2, built in 03)
--   Dim_Material
--   Dim_Plant
--   Dim_Date    (one physical table, ROLE-PLAYED as order / promised / receipt date)
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Dim_Date: one row per calendar day covering every date in the data.
-- date_key is a smart integer key YYYYMMDD (readable, sorts correctly).
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE dim_date AS
WITH bounds AS (
    SELECT
        LEAST(  (SELECT MIN(order_date)    FROM raw_po_header),
                (SELECT MIN(promised_date) FROM raw_po_line))      AS min_d,
        GREATEST((SELECT MAX(receipt_date) FROM raw_goods_receipts),
                 (SELECT MAX(promised_date) FROM raw_po_line),
                 (SELECT MAX(invoice_date) FROM raw_invoices))     AS max_d
)
SELECT
    CAST(strftime(d, '%Y%m%d') AS INTEGER)   AS date_key,
    CAST(d AS DATE)                          AS full_date,
    year(d)                                  AS year,
    quarter(d)                               AS quarter,
    month(d)                                 AS month,
    monthname(d)                             AS month_name,
    weekofyear(d)                            AS week_of_year,
    dayname(d)                               AS day_name,
    isodow(d) IN (6, 7)                      AS is_weekend
FROM bounds, generate_series(min_d, max_d, INTERVAL 1 DAY) AS t(d);

-- Role-playing views: same table, different business meaning.
-- BI tools then show "Order Month", "Promised Month", "Receipt Month" separately.
CREATE OR REPLACE VIEW dim_order_date    AS SELECT date_key AS order_date_key,    full_date AS order_date,    year AS order_year,    month AS order_month    FROM dim_date;
CREATE OR REPLACE VIEW dim_promised_date AS SELECT date_key AS promised_date_key, full_date AS promised_date, year AS promised_year, month AS promised_month FROM dim_date;
CREATE OR REPLACE VIEW dim_receipt_date  AS SELECT date_key AS receipt_date_key,  full_date AS receipt_date,  year AS receipt_year,  month AS receipt_month  FROM dim_date;

-- -----------------------------------------------------------------------------
-- Dim_Material: surrogate key + natural key + descriptive attributes.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE dim_material AS
SELECT
    ROW_NUMBER() OVER (ORDER BY material_id)  AS material_key,
    material_id,
    description                               AS material_description,
    category                                  AS material_category,
    uom,
    base_price                                AS standard_price,
    std_lead_days
FROM raw_materials;

-- -----------------------------------------------------------------------------
-- Dim_Plant
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE dim_plant AS
SELECT
    ROW_NUMBER() OVER (ORDER BY plant_id)     AS plant_key,
    plant_id,
    plant_name,
    region,
    country
FROM raw_plants;

-- -----------------------------------------------------------------------------
-- Fact_PurchaseOrderLine
-- Receipts (many per line) and invoices are rolled UP to the PO-line grain first,
-- so the fact never fans out: exactly one row per po_number + po_line.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TABLE fact_purchase_order_line AS
WITH receipts_per_line AS (
    -- a line can be received in several partial deliveries
    SELECT
        po_number,
        po_line,
        CAST(SUM(quantity_received) AS INTEGER) AS quantity_received,
        MIN(receipt_date)      AS first_receipt_date,
        MAX(receipt_date)      AS last_receipt_date,   -- the line is "delivered" when the LAST receipt lands
        COUNT(*)               AS receipt_count
    FROM raw_goods_receipts
    GROUP BY po_number, po_line
),
invoices_per_line AS (
    SELECT
        po_number,
        po_line,
        CAST(SUM(quantity_invoiced) AS INTEGER)             AS quantity_invoiced,
        SUM(quantity_invoiced * unit_price_invoiced)        AS invoice_amount,
        SUM(quantity_invoiced * unit_price_invoiced)
          / NULLIF(SUM(quantity_invoiced), 0)               AS unit_price_invoiced
    FROM raw_invoices
    GROUP BY po_number, po_line
),
po AS (
    -- line + header, with the vendor re-pointed to its GOLDEN id (dedup from step 02)
    SELECT
        l.po_number,
        l.po_line,
        h.order_date,
        l.promised_date,
        x.golden_vendor_id,
        h.vendor_id          AS source_vendor_id,   -- kept for lineage / audit
        h.plant_id,
        l.material_id,
        l.quantity,
        l.unit_price
    FROM raw_po_line   l
    JOIN raw_po_header h ON h.po_number = l.po_number
    JOIN vendor_xref   x ON x.source_vendor_id = h.vendor_id
)
SELECT
    -- keys ----------------------------------------------------------------
    po.po_number,                                            -- degenerate dimension
    po.po_line,                                              -- degenerate dimension
    v.vendor_sk,                                             -- SCD2 version valid on order date
    m.material_key,
    p.plant_key,
    CAST(strftime(po.order_date,          '%Y%m%d') AS INTEGER) AS order_date_key,
    CAST(strftime(po.promised_date,       '%Y%m%d') AS INTEGER) AS promised_date_key,
    CAST(strftime(r.last_receipt_date,    '%Y%m%d') AS INTEGER) AS receipt_date_key,
    po.source_vendor_id,

    -- dates kept on the fact for convenience (also reachable via dim_date) --
    po.order_date,
    po.promised_date,
    r.last_receipt_date                                      AS receipt_date,

    -- measures --------------------------------------------------------------
    po.quantity                                              AS quantity_ordered,
    po.unit_price,
    ROUND(po.quantity * po.unit_price, 2)                    AS line_amount,
    COALESCE(r.quantity_received, 0)                         AS quantity_received,
    r.receipt_count,
    i.quantity_invoiced,
    ROUND(i.unit_price_invoiced, 2)                          AS unit_price_invoiced,
    ROUND(i.invoice_amount, 2)                               AS invoice_amount,
    date_diff('day', po.order_date, r.last_receipt_date)     AS lead_time_days,
    GREATEST(date_diff('day', po.promised_date, r.last_receipt_date), 0) AS days_late,

    -- flags used by OTIF -------------------------------------------------------
    (r.last_receipt_date <= po.promised_date)                AS is_on_time,
    (COALESCE(r.quantity_received, 0) >= po.quantity)        AS is_in_full
FROM po
LEFT JOIN receipts_per_line r USING (po_number, po_line)
LEFT JOIN invoices_per_line i USING (po_number, po_line)
LEFT JOIN dim_material m ON m.material_id = po.material_id
LEFT JOIN dim_plant    p ON p.plant_id    = po.plant_id
-- SCD2 "point-in-time" join: pick the vendor version valid on the ORDER date
LEFT JOIN dim_vendor   v ON v.vendor_id   = po.golden_vendor_id
                        AND po.order_date BETWEEN v.effective_from AND v.effective_to;

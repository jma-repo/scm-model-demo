-- =============================================================================
-- KPI 4: 3-way match exceptions (PO vs Goods Receipt vs Invoice)
--   Accounts Payable should only pay when all three agree:
--     PRICE : invoice unit price within 1% of the PO price
--     QTY   : quantity invoiced <= quantity actually received
--   Anything else is blocked for payment and needs a buyer/AP review.
-- Output: summary per exception type, then the worst lines by $ at risk.
-- =============================================================================
WITH match_check AS (
    SELECT
        f.po_number,
        f.po_line,
        f.source_vendor_id,
        f.quantity_ordered,
        f.quantity_received,
        f.quantity_invoiced,
        f.unit_price,
        f.unit_price_invoiced,
        f.invoice_amount,
        -- what we SHOULD be billed: qty we received x price we agreed
        ROUND(f.quantity_received * f.unit_price, 2)                       AS expected_amount,
        ABS(f.unit_price_invoiced - f.unit_price) / f.unit_price > 0.01    AS price_mismatch,
        f.quantity_invoiced > f.quantity_received                          AS qty_mismatch
    FROM fact_purchase_order_line f
),
exceptions AS (
    SELECT
        *,
        CASE
            WHEN price_mismatch AND qty_mismatch THEN 'PRICE + QTY'
            WHEN price_mismatch                  THEN 'PRICE'
            ELSE                                      'QTY (billed > received)'
        END                                                  AS exception_type,
        ROUND(invoice_amount - expected_amount, 2)           AS amount_at_risk   -- >0 = overbilled
    FROM match_check
    WHERE price_mismatch OR qty_mismatch
)
SELECT
    exception_type,
    -- window aggregates give the summary on every row, no second query needed
    COUNT(*)                  OVER (PARTITION BY exception_type)            AS lines_of_type,
    -- overbilled $ = what AP would overpay if these invoices were paid as billed
    ROUND(SUM(GREATEST(amount_at_risk, 0)) OVER (PARTITION BY exception_type), 0) AS type_overbilled_cad,
    po_number,
    po_line,
    quantity_ordered  AS qty_po,
    quantity_received AS qty_gr,
    quantity_invoiced AS qty_inv,
    unit_price        AS price_po,
    unit_price_invoiced AS price_inv,
    amount_at_risk
FROM exceptions
-- keep the 5 biggest (absolute $) exceptions of each type
QUALIFY ROW_NUMBER() OVER (PARTITION BY exception_type ORDER BY ABS(amount_at_risk) DESC) <= 5
ORDER BY exception_type, ABS(amount_at_risk) DESC;

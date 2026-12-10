-- =============================================================================
-- 03_dim_vendor_scd2.sql  -- "GOLD" layer: Dim_Vendor as Slowly Changing Dimension Type 2
--
-- Why SCD2: vendor TIER (Strategic / Preferred / Approved) changes over time.
-- If we overwrite it (SCD1), a PO placed in March with a then-"Approved"
-- vendor would be reported as "Strategic" today -> history is rewritten.
-- With SCD2 every version gets its own surrogate key (vendor_sk) and a validity
-- window, and each fact row points at the version valid on its ORDER DATE.
--
-- Columns:
--   vendor_sk       surrogate key (one per version)  <- facts join on this
--   vendor_id       business/natural key (golden vendor id), repeats per version
--   effective_from  first day the version is valid
--   effective_to    last day the version is valid ('9999-12-31' = open-ended)
--   is_current      TRUE only for the latest version
-- =============================================================================

CREATE OR REPLACE SEQUENCE seq_vendor_sk START 1;

CREATE OR REPLACE TABLE dim_vendor (
    vendor_sk       INTEGER PRIMARY KEY DEFAULT nextval('seq_vendor_sk'),
    vendor_id       VARCHAR NOT NULL,
    vendor_name     VARCHAR,
    city            VARCHAR,
    region          VARCHAR,
    tier            VARCHAR,          -- the SCD2-tracked attribute
    effective_from  DATE    NOT NULL,
    effective_to    DATE    NOT NULL,
    is_current      BOOLEAN NOT NULL
);

-- ---------------------------------------------------------------------------
-- Initial load: one open version per golden vendor, valid from the start of
-- history. (Duplicates are already merged, so this is one row per supplier.)
-- ---------------------------------------------------------------------------
INSERT INTO dim_vendor (vendor_id, vendor_name, city, region, tier,
                        effective_from, effective_to, is_current)
SELECT golden_vendor_id, vendor_name, city, region, tier,
       DATE '1900-01-01', DATE '9999-12-31', TRUE
FROM golden_vendor
ORDER BY golden_vendor_id;

-- ---------------------------------------------------------------------------
-- Incremental load: apply the tier-change feed with ONE MERGE statement.
--
-- Classic SCD2-in-a-single-MERGE trick (same pattern as Delta Lake on Databricks):
--   The source is the change feed UNION'ed with itself:
--     (a) rows WITH a merge_key   -> MATCH the current version -> UPDATE = close it
--     (b) rows with merge_key NULL -> can never match            -> INSERT = new version
--   Branch (b) only includes vendors whose tier actually changed, so
--   re-running the feed is idempotent (no duplicate versions).
-- ---------------------------------------------------------------------------
MERGE INTO dim_vendor AS tgt
USING (
    -- (a) used to find + expire the current row
    SELECT c.vendor_id AS merge_key, c.vendor_id, c.new_tier, c.change_date,
           g.vendor_name, g.city, g.region
    FROM raw_vendor_tier_changes c
    JOIN golden_vendor g ON g.golden_vendor_id = c.vendor_id

    UNION ALL

    -- (b) NULL merge_key forces the NOT MATCHED branch -> insert the new version
    SELECT NULL AS merge_key, c.vendor_id, c.new_tier, c.change_date,
           g.vendor_name, g.city, g.region
    FROM raw_vendor_tier_changes c
    JOIN golden_vendor g ON g.golden_vendor_id = c.vendor_id
    JOIN dim_vendor d
      ON d.vendor_id = c.vendor_id
     AND d.is_current
     AND d.tier IS DISTINCT FROM c.new_tier             -- only real changes
) AS src
ON  tgt.vendor_id = src.merge_key
AND tgt.is_current

-- Close the old version: valid until the day BEFORE the change.
WHEN MATCHED AND tgt.tier IS DISTINCT FROM src.new_tier THEN UPDATE SET
    effective_to = src.change_date - INTERVAL 1 DAY,
    is_current   = FALSE

-- Open the new version: copy descriptive attributes from the golden record.
WHEN NOT MATCHED THEN INSERT
    (vendor_id, vendor_name, city, region, tier, effective_from, effective_to, is_current)
VALUES (src.vendor_id, src.vendor_name, src.city, src.region, src.new_tier,
        src.change_date, DATE '9999-12-31', TRUE);

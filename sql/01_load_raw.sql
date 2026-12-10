-- =============================================================================
-- 01_load_raw.sql  -- "BRONZE" layer
-- Land the raw CSV extracts as-is into DuckDB tables, prefixed raw_.
-- No business logic here: in production this is the immutable copy of the
-- source system extract (SAP tables LFA1, MARA, EKKO, EKPO, MSEG, RSEG...).
-- {raw_dir} is substituted by run_all.py.
-- =============================================================================

CREATE OR REPLACE TABLE raw_vendors             AS SELECT * FROM read_csv_auto('{raw_dir}/vendors.csv');
CREATE OR REPLACE TABLE raw_vendor_tier_changes AS SELECT * FROM read_csv_auto('{raw_dir}/vendor_tier_changes.csv');
CREATE OR REPLACE TABLE raw_materials           AS SELECT * FROM read_csv_auto('{raw_dir}/materials.csv');
CREATE OR REPLACE TABLE raw_plants              AS SELECT * FROM read_csv_auto('{raw_dir}/plants.csv');
CREATE OR REPLACE TABLE raw_po_header           AS SELECT * FROM read_csv_auto('{raw_dir}/po_header.csv');
CREATE OR REPLACE TABLE raw_po_line             AS SELECT * FROM read_csv_auto('{raw_dir}/po_line.csv');
CREATE OR REPLACE TABLE raw_goods_receipts      AS SELECT * FROM read_csv_auto('{raw_dir}/goods_receipts.csv');
CREATE OR REPLACE TABLE raw_invoices            AS SELECT * FROM read_csv_auto('{raw_dir}/invoices.csv');

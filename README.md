# Supply Chain Procure-to-Pay Data Model: a small demo (Python + DuckDB)

```bash
pip install -r requirements.txt
python run_all.py          # end to end in under 1 second, prints DQ results + KPIs
```

The pipeline generates synthetic SAP-like P2P data, cleans the vendor master, builds an
SCD2 vendor dimension with `MERGE`, loads a star schema, runs data quality checks and prints 4 KPIs.
All data is **synthetic**. The database is written to `data/scm.duckdb`.

| Step | File | Layer |
|---|---|---|
| Generate ~5,000 PO lines (vendors, MRO materials, plants, PO, GR, invoice) | `generate_data.py` | source |
| Land raw CSVs | `sql/01_load_raw.sql` | bronze |
| Vendor match-and-merge → golden vendor + mapping table | `sql/02_vendor_dedup.sql` | silver |
| Dim_Vendor SCD Type 2 via `MERGE` | `sql/03_dim_vendor_scd2.sql` | gold |
| Star schema (fact + dims + role-playing date) | `sql/04_star_schema.sql` | gold |
| Data quality checks (PASS/FAIL) | `sql/05_data_quality.sql` | gold |
| KPIs: OTIF, lead time, top-3 spend, 3-way match | `sql/06-09_kpi_*.sql` | consumption |

Issues built into the data on purpose: about 16% of lines are late, 262 lines arrive in 2 partial receipts, about 2% are short-shipped,
about 2% of invoices have a price mismatch, and 8 duplicate vendors (`ABC Valves Inc.` / `ABC Valves Inc` / `A.B.C. Valves Incorporated`).

## ER diagram

```mermaid
erDiagram
    DIM_VENDOR   ||--o{ FACT_PURCHASE_ORDER_LINE : "vendor_sk (version valid on order date)"
    DIM_MATERIAL ||--o{ FACT_PURCHASE_ORDER_LINE : material_key
    DIM_PLANT    ||--o{ FACT_PURCHASE_ORDER_LINE : plant_key
    DIM_DATE     ||--o{ FACT_PURCHASE_ORDER_LINE : "order_date_key"
    DIM_DATE     ||--o{ FACT_PURCHASE_ORDER_LINE : "promised_date_key"
    DIM_DATE     ||--o{ FACT_PURCHASE_ORDER_LINE : "receipt_date_key"

    FACT_PURCHASE_ORDER_LINE {
        bigint po_number PK "degenerate dim"
        int    po_line   PK "degenerate dim"
        int    vendor_sk FK
        int    material_key FK
        int    plant_key FK
        int    order_date_key FK
        int    promised_date_key FK
        int    receipt_date_key FK
        int    quantity_ordered
        double unit_price
        double line_amount
        int    quantity_received
        int    quantity_invoiced
        double invoice_amount
        int    lead_time_days
        int    days_late
        bool   is_on_time
        bool   is_in_full
    }
    DIM_VENDOR {
        int     vendor_sk PK "surrogate, one per version"
        varchar vendor_id "golden business key"
        varchar vendor_name
        varchar tier "SCD2 tracked"
        date    effective_from
        date    effective_to
        bool    is_current
    }
    DIM_MATERIAL {
        int     material_key PK
        varchar material_id
        varchar material_description
        varchar material_category
        int     std_lead_days
    }
    DIM_PLANT {
        int     plant_key PK
        varchar plant_id
        varchar plant_name
        varchar region
    }
    DIM_DATE {
        int  date_key PK "YYYYMMDD"
        date full_date
        int  year
        int  quarter
        int  month
    }
```

## Grain

**One row in `fact_purchase_order_line` = one purchase order line (`po_number` + `po_line`).**
Goods receipts (which can be partial, so several per line) and invoices are first rolled up to that grain.
That keeps the fact from fanning out, and a DQ check confirms that fact rows = source PO lines.
`Dim_Date` is one physical table used in 3 roles: order, promised and receipt date (with views `dim_order_date` etc.).

## Why SCD2 on vendor

Vendor **tier** (Strategic / Preferred / Approved) changes over time, and it drives sourcing decisions and reporting.
With SCD1 (overwrite), a PO placed in March with an *Approved* vendor that becomes *Strategic* in July would be
reported as *Strategic* spend, which rewrites history. With SCD2, each change creates a new row with its own `vendor_sk`
and an `effective_from` / `effective_to` window. The fact joins to the version **valid on the order date**.
In the demo, 5 vendors change tier mid-2025. A single `MERGE` closes the old row and inserts the new one
(the "union the change feed with a NULL merge key" pattern). It is idempotent: re-running it adds no versions.

## How the vendor dedup works

1. **Normalize**: lower-case, strip punctuation (`A.B.C.` → `abc`), `&` → `and`, remove legal suffixes
   (`inc, incorporated, ltd, limited, corp, co, llc`), collapse spaces.
2. **Match**: pairs with an identical normalized name, **or** Jaro-Winkler similarity ≥ 0.93 (catches typos like
   `Suply`, `Service/Services`). Pairs are only compared **within the same region** (blocking), which cuts false matches and comparisons.
3. **Cluster & survive**: each record maps to the oldest record it matched. That record is the **golden vendor**.
4. **Outputs**: `vendor_xref` (source_vendor_id → golden_vendor_id, the mapping table) and `golden_vendor`.
   Facts are re-pointed to the golden ID, so spend and OTIF are no longer split across duplicates.

Result: 28 raw vendor records → 20 golden vendors. In production you would add more evidence (tax ID / GST number,
bank account, address), connected-components clustering, and a data-steward review queue for borderline scores.

## How this would scale on Azure Databricks

- **Medallion**: *bronze* = raw SAP extracts landed as-is in Delta (via ADF / SAP connector / CDC), with ingest metadata.
  *Silver* = typed, deduplicated, conformed data (golden vendor, `vendor_xref`). *Gold* = the star schema + KPI tables for Power BI.
- **Delta Lake `MERGE INTO`**: the SCD2 statement in `03_dim_vendor_scd2.sql` moves over almost unchanged.
  Incremental loads `MERGE` only changed PO lines / receipts on the business key, instead of full reloads.
  Delta's ACID transactions and time travel give an audit trail and easy rollback.
- **Scale**: Spark runs the same SQL over billions of rows. Partition / liquid-cluster the fact by order date,
  and use blocking keys (region, first token of the name) so fuzzy vendor matching is not an N² comparison.
- **Unity Catalog**: `catalog.schema.table` governance (e.g. `scm.gold.fact_purchase_order_line`), column-level lineage
  from SAP to KPI, access control (e.g. mask vendor bank details), and tags / comments as the data dictionary.
- **Quality**: the checks in `05_data_quality.sql` become Delta Live Tables / Lakeflow *expectations*
  (or Great Expectations) that quarantine or fail bad batches.
- **Orchestration**: Databricks Workflows run bronze → silver → gold, replacing `run_all.py`.

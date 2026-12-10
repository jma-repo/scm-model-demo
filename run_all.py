"""
One-command pipeline:  python run_all.py

  1. generate synthetic SAP-like P2P data       -> data/raw/*.csv
  2. load raw (bronze)                          -> sql/01_load_raw.sql
  3. vendor dedup / golden record (silver)      -> sql/02_vendor_dedup.sql
  4. Dim_Vendor SCD2 via MERGE (gold)           -> sql/03_dim_vendor_scd2.sql
  5. star schema (gold)                         -> sql/04_star_schema.sql
  6. data quality checks (pass/fail)            -> sql/05_data_quality.sql
  7. KPI queries                                -> sql/06..09_kpi_*.sql

Result database: data/scm.duckdb (open it with the duckdb CLI or Python to explore).
"""
import sys
import time
from pathlib import Path

import duckdb

import generate_data

ROOT = Path(__file__).parent
SQL = ROOT / "sql"
DB_PATH = ROOT / "data" / "scm.duckdb"
RAW_DIR = (ROOT / "data" / "raw").as_posix()


def banner(text):
    print("\n" + "=" * 100 + f"\n{text}\n" + "=" * 100)


def run_sql_file(con, name):
    sql = (SQL / name).read_text().replace("{raw_dir}", RAW_DIR)
    con.execute(sql)  # DuckDB runs multi-statement scripts in one call


def show(con, name, title, max_rows=60):
    banner(title)
    sql = (SQL / name).read_text()
    con.sql(sql).show(max_rows=max_rows, max_width=200)


def main():
    t0 = time.time()

    banner("STEP 1  Generate synthetic P2P data")
    for table, n in generate_data.main().items():
        print(f"  {table:<22}{n:>6} rows")

    DB_PATH.unlink(missing_ok=True)
    con = duckdb.connect(str(DB_PATH))

    banner("STEP 2-5  Load raw -> vendor dedup -> Dim_Vendor SCD2 (MERGE) -> star schema")
    for f in ["01_load_raw.sql", "02_vendor_dedup.sql", "03_dim_vendor_scd2.sql", "04_star_schema.sql"]:
        run_sql_file(con, f)
        print(f"  ran {f}")

    banner("Vendor dedup: matched pairs (match evidence)")
    con.sql("""SELECT vendor_id_a, name_a, vendor_id_b, name_b, similarity, match_rule
               FROM stg_vendor_match_pairs ORDER BY vendor_id_a, vendor_id_b""").show(max_width=200)
    n_raw, n_gold = con.sql("SELECT (SELECT COUNT(*) FROM raw_vendors), (SELECT COUNT(*) FROM golden_vendor)").fetchall()[0]
    print(f"  {n_raw} raw vendor records -> {n_gold} golden vendors ({n_raw - n_gold} duplicates merged)")
    con.sql("""SELECT golden_vendor_id, vendor_name, source_record_count, source_vendor_ids
               FROM golden_vendor WHERE source_record_count > 1 ORDER BY golden_vendor_id""").show(max_width=200)

    banner("Dim_Vendor SCD2: vendors with more than one version")
    con.sql("""SELECT vendor_sk, vendor_id, vendor_name, tier, effective_from, effective_to, is_current
               FROM dim_vendor
               WHERE vendor_id IN (SELECT vendor_id FROM dim_vendor GROUP BY 1 HAVING COUNT(*) > 1)
               ORDER BY vendor_id, effective_from""").show(max_width=200)

    banner("Star schema row counts")
    con.sql("""SELECT 'fact_purchase_order_line' AS table_name, COUNT(*) AS row_count FROM fact_purchase_order_line
               UNION ALL SELECT 'dim_vendor',   COUNT(*) FROM dim_vendor
               UNION ALL SELECT 'dim_material', COUNT(*) FROM dim_material
               UNION ALL SELECT 'dim_plant',    COUNT(*) FROM dim_plant
               UNION ALL SELECT 'dim_date',     COUNT(*) FROM dim_date""").show()

    show(con, "05_data_quality.sql", "STEP 6  Data quality checks")
    failures = con.sql(f"SELECT COUNT(*) FROM ({(SQL / '05_data_quality.sql').read_text().rstrip().rstrip(';')}) WHERE result = 'FAIL'").fetchall()[0][0]
    print(f"  DATA QUALITY: {'ALL PASSED' if failures == 0 else f'{failures} CHECK(S) FAILED'}")

    show(con, "06_kpi_otif_by_vendor.sql", "KPI 1  OTIF % by vendor (worst first)")
    show(con, "07_kpi_lead_time_by_category.sql", "KPI 2  Average lead time by material category")
    show(con, "08_kpi_top_vendors_by_spend.sql", "KPI 3  Top 3 vendors by spend per category (DENSE_RANK)")
    show(con, "09_kpi_three_way_match.sql", "KPI 4  3-way match exceptions (top 5 per type by $ at risk)")

    con.close()
    print(f"\nDone in {time.time() - t0:.1f}s. Database: {DB_PATH.relative_to(ROOT)}")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())

"""
Synthetic SAP-like procure-to-pay (P2P) data generator.

Writes CSVs to ./data/raw that mimic SAP tables (simplified):
  vendors.csv              ~ LFA1  (vendor master; contains DUPLICATE vendors)
  vendor_tier_changes.csv  ~ change feed: vendors whose tier changes mid-year (drives SCD2)
  materials.csv            ~ MARA  (MRO materials: valves, pipe, pump parts, ...)
  plants.csv               ~ T001W (plants / facilities)
  po_header.csv            ~ EKKO  (purchase order header)
  po_line.csv              ~ EKPO  (purchase order line + promised date from EKET)
  goods_receipts.csv       ~ MSEG/EKBE movement type 101 (can be several per PO line)
  invoices.csv             ~ RSEG  (invoice line, one per PO line)

Realistic issues baked in (on purpose):
  * ~15% of PO lines delivered late
  * ~6% of PO lines received in two partial receipts; ~2% never fully received (short)
  * ~2% of invoices billed at a price different from the PO price
  * duplicate vendors with slightly different names ("ABC Valves Inc." vs "ABC Valves Inc")

Pure standard library -> deterministic (seeded) and fast.
"""
import csv
import random
from datetime import date, timedelta
from pathlib import Path

SEED = 42
N_PO_LINES = 5000
YEAR_START = date(2025, 1, 1)
YEAR_END = date(2025, 12, 31)
OUT_DIR = Path(__file__).parent / "data" / "raw"

rnd = random.Random(SEED)


def write_csv(name, header, rows):
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    with open(OUT_DIR / name, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(header)
        w.writerows(rows)
    return len(rows)


# --------------------------------------------------------------------------
# Plants
# --------------------------------------------------------------------------
PLANTS = [
    ("P100", "Edmonton Terminal", "AB", "Canada"),
    ("P200", "Hardisty Terminal", "AB", "Canada"),
    ("P300", "Regina Pump Station", "SK", "Canada"),
    ("P400", "Sarnia Terminal", "ON", "Canada"),
    ("P500", "Superior Terminal", "WI", "USA"),
    ("P600", "Calgary Warehouse", "AB", "Canada"),
]

# --------------------------------------------------------------------------
# Materials: (category, typical lead days, list of (description, base price))
# --------------------------------------------------------------------------
CATALOG = {
    "Valves": (28, [
        ("Gate Valve 6in Class 600", 2400), ("Ball Valve 2in Class 300", 650),
        ("Check Valve 4in Class 600", 1500), ("Globe Valve 3in Class 300", 1100),
        ("Butterfly Valve 12in", 3200), ("Pressure Relief Valve 1in", 900),
        ("Plug Valve 8in", 4100), ("Needle Valve 1/2in", 120),
    ]),
    "Pipe & Fittings": (21, [
        ("Line Pipe 12in X52 (per m)", 310), ("Line Pipe 24in X70 (per m)", 780),
        ("Weld Elbow 90deg 12in", 260), ("Weld Tee 12in", 340),
        ("Flange WN 6in Class 600", 210), ("Reducer 12x8in", 190),
        ("Stud Bolt Kit 6in", 45), ("Spiral Wound Gasket 6in", 18),
    ]),
    "Pump Parts": (35, [
        ("Mechanical Seal Cartridge", 5200), ("Pump Impeller 14in", 7800),
        ("Pump Bearing Set", 1250), ("Wear Ring Set", 880),
        ("Pump Shaft Sleeve", 640), ("Coupling Element", 310),
        ("Lube Oil Filter", 55), ("Casing Gasket Kit", 140),
    ]),
    "Instrumentation": (30, [
        ("Pressure Transmitter", 2100), ("Temperature Transmitter", 1400),
        ("Flow Meter Ultrasonic 12in", 18500), ("Level Switch", 760),
        ("Pressure Gauge 4in", 95), ("Thermowell 1in", 80),
    ]),
    "Electrical": (18, [
        ("Motor 500HP 4160V", 42000), ("VFD 250HP", 31000),
        ("Cable Tray 3m", 120), ("MCC Bucket", 4800),
        ("Explosion-proof Junction Box", 650), ("Cable 3C 4/0 (per m)", 28),
    ]),
    "Safety & PPE": (7, [
        ("H2S Personal Monitor", 450), ("FR Coverall", 160),
        ("Hard Hat", 35), ("Safety Glasses (box)", 60),
        ("Fall Arrest Harness", 290), ("Spill Kit 55gal", 380),
    ]),
}

materials = []  # (material_id, description, category, uom, base_price, lead_days)
mid = 100000
for cat, (lead, items) in CATALOG.items():
    for desc, price in items:
        mid += 1
        uom = "M" if "(per m)" in desc else "EA"
        materials.append((f"M{mid}", desc, cat, uom, price, lead))

# --------------------------------------------------------------------------
# Vendors (+ intentional duplicates)
# Each vendor "specialises" in 1-2 categories so spend rankings are meaningful.
# --------------------------------------------------------------------------
BASE_VENDORS = [
    ("ABC Valves Inc.", "Calgary", "AB", ["Valves"]),
    ("Prairie Flow Control Ltd.", "Edmonton", "AB", ["Valves", "Instrumentation"]),
    ("Northern Valve & Actuator Corp", "Sarnia", "ON", ["Valves"]),
    ("Great Lakes Pipe Supply", "Superior", "WI", ["Pipe & Fittings"]),
    ("Western Steel Pipe Co.", "Regina", "SK", ["Pipe & Fittings"]),
    ("Keystone Fittings LLC", "Duluth", "MN", ["Pipe & Fittings"]),
    ("Rotary Pump Services Ltd.", "Edmonton", "AB", ["Pump Parts"]),
    ("Ironwood Pump Parts Inc", "Houston", "TX", ["Pump Parts"]),
    ("Precision Seal Technologies", "Calgary", "AB", ["Pump Parts"]),
    ("Maple Instrumentation Inc.", "Toronto", "ON", ["Instrumentation"]),
    ("Rockies Controls & Metering", "Calgary", "AB", ["Instrumentation"]),
    ("Boreal Electric Supply Ltd.", "Edmonton", "AB", ["Electrical"]),
    ("Voltline Industrial Corp.", "Winnipeg", "MB", ["Electrical"]),
    ("Summit Motors & Drives Inc.", "Milwaukee", "WI", ["Electrical"]),
    ("SafeGuard PPE Distributors", "Regina", "SK", ["Safety & PPE"]),
    ("Frontier Safety Products Inc.", "Calgary", "AB", ["Safety & PPE"]),
    ("Pipeline MRO Partners", "Edmonton", "AB", ["Valves", "Pipe & Fittings", "Pump Parts"]),
    ("Hudson Industrial Supply Co.", "Sarnia", "ON", ["Electrical", "Safety & PPE"]),
    ("Chinook Fabrication Ltd.", "Lethbridge", "AB", ["Pipe & Fittings"]),
    ("Aurora Process Instruments", "Edmonton", "AB", ["Instrumentation"]),
]
TIERS = ["Strategic", "Preferred", "Approved"]

# Duplicates: (index of original, misspelled/variant name). These are the kind of
# records created when someone sets up a vendor twice in SAP instead of searching.
DUPLICATES = [
    (0, "ABC Valves Inc"),                       # missing period
    (0, "A.B.C. Valves Incorporated"),           # punctuation + long-form suffix
    (1, "PRAIRIE FLOW CONTROL LIMITED"),         # upper case + Limited vs Ltd.
    (3, "Great Lakes Pipe Suply"),               # typo
    (6, "Rotary Pump Service Ltd"),              # singular/plural
    (11, "Boreal Electric Supply"),              # suffix dropped
    (14, "Safeguard P.P.E. Distributors"),       # case + punctuation
    (16, "Pipeline M.R.O. Partners Inc."),       # punctuation + suffix added
]

vendors = []  # (vendor_id, name, city, region, tier, created_on)
vendor_cats = {}  # vendor_id -> categories
for i, (name, city, reg, cats) in enumerate(BASE_VENDORS):
    vid = f"V{1000 + i}"
    vendors.append((vid, name, city, reg, rnd.choice(TIERS), "2018-03-01"))
    vendor_cats[vid] = cats
for j, (orig_idx, dup_name) in enumerate(DUPLICATES):
    vid = f"V{2000 + j}"
    _, _, city, reg, tier, _ = vendors[orig_idx]
    vendors.append((vid, dup_name, city, reg, tier, "2023-06-15"))
    vendor_cats[vid] = BASE_VENDORS[orig_idx][3]

# Mid-year tier changes (on the ORIGINAL vendor ids = future golden ids).
tier_changes = []
for idx, change_date in [(0, "2025-07-01"), (3, "2025-05-15"), (7, "2025-09-01"),
                         (12, "2025-08-01"), (16, "2025-06-01")]:
    vid, _, _, _, old_tier, _ = vendors[idx]
    new_tier = rnd.choice([t for t in TIERS if t != old_tier])
    tier_changes.append((vid, new_tier, change_date))

# --------------------------------------------------------------------------
# Purchase orders, goods receipts, invoices
# --------------------------------------------------------------------------
mat_by_cat = {}
for m in materials:
    mat_by_cat.setdefault(m[2], []).append(m)

po_headers, po_lines, receipts, invoices = [], [], [], []
po_num, gr_num, inv_num = 4500000000, 5000000000, 5100000000
n_days = (YEAR_END - YEAR_START).days + 1

while len(po_lines) < N_PO_LINES:
    po_num += 1
    vendor = rnd.choice(vendors)
    vid = vendor[0]
    plant = rnd.choice(PLANTS)[0]
    order_date = YEAR_START + timedelta(days=rnd.randrange(n_days))
    po_headers.append((po_num, vid, plant, order_date.isoformat(), "CAD", rnd.choice(["PURCH01", "PURCH02", "PURCH03"])))

    for line_no in range(10, 10 * rnd.randint(1, 5) + 1, 10):  # SAP-style line numbers 10, 20, ...
        if len(po_lines) >= N_PO_LINES:
            break
        cat = rnd.choice(vendor_cats[vid])
        m = rnd.choice(mat_by_cat[cat])
        mat_id, _, _, uom, base_price, lead = m
        qty = rnd.randint(1, 200) if base_price < 500 else rnd.randint(1, 12)
        unit_price = round(base_price * rnd.uniform(0.9, 1.1), 2)
        promised = order_date + timedelta(days=lead + rnd.randint(-3, 7))
        po_lines.append((po_num, line_no, mat_id, qty, uom, unit_price, promised.isoformat()))

        # ---- Goods receipts -------------------------------------------------
        late = rnd.random() < 0.15                    # ~15% late
        final_receipt = promised + timedelta(days=rnd.randint(1, 30) if late else -rnd.randint(0, 5))
        final_receipt = max(final_receipt, order_date + timedelta(days=1))
        r = rnd.random()
        if r < 0.02:          # short shipment: only part ever arrives
            received = [(final_receipt, max(1, int(qty * rnd.uniform(0.4, 0.9))))] if qty > 1 else [(final_receipt, qty)]
        elif r < 0.08 and qty > 1:  # partial receipts: two deliveries
            first_qty = max(1, int(qty * rnd.uniform(0.3, 0.7)))
            first_date = max(order_date + timedelta(days=1), final_receipt - timedelta(days=rnd.randint(3, 14)))
            received = [(first_date, first_qty), (final_receipt, qty - first_qty)]
        else:
            received = [(final_receipt, qty)]
        for d, q in received:
            gr_num += 1
            receipts.append((gr_num, po_num, line_no, d.isoformat(), q))

        # ---- Invoice --------------------------------------------------------
        inv_num += 1
        inv_price = unit_price
        if rnd.random() < 0.02:                       # ~2% price mismatch
            inv_price = round(unit_price * rnd.choice([rnd.uniform(1.05, 1.20), rnd.uniform(0.85, 0.95)]), 2)
        inv_qty = qty  # vendor bills the ORDERED qty -> mismatch on short shipments
        inv_date = final_receipt + timedelta(days=rnd.randint(1, 20))
        invoices.append((inv_num, po_num, line_no, inv_date.isoformat(), inv_qty, inv_price))


def main():
    counts = {
        "plants": write_csv("plants.csv", ["plant_id", "plant_name", "region", "country"], PLANTS),
        "materials": write_csv("materials.csv", ["material_id", "description", "category", "uom", "base_price", "std_lead_days"], materials),
        "vendors": write_csv("vendors.csv", ["vendor_id", "vendor_name", "city", "region", "tier", "created_on"], vendors),
        "vendor_tier_changes": write_csv("vendor_tier_changes.csv", ["vendor_id", "new_tier", "change_date"], tier_changes),
        "po_header": write_csv("po_header.csv", ["po_number", "vendor_id", "plant_id", "order_date", "currency", "purchasing_group"], po_headers),
        "po_line": write_csv("po_line.csv", ["po_number", "po_line", "material_id", "quantity", "uom", "unit_price", "promised_date"], po_lines),
        "goods_receipts": write_csv("goods_receipts.csv", ["gr_id", "po_number", "po_line", "receipt_date", "quantity_received"], receipts),
        "invoices": write_csv("invoices.csv", ["invoice_id", "po_number", "po_line", "invoice_date", "quantity_invoiced", "unit_price_invoiced"], invoices),
    }
    return counts


if __name__ == "__main__":
    print(main())

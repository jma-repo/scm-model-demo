-- =============================================================================
-- 02_vendor_dedup.sql  -- "SILVER" layer: vendor master data cleanup
--
-- Problem: the same supplier was created more than once in SAP, e.g.
--   V1000 "ABC Valves Inc."   V2000 "ABC Valves Inc"   V2001 "A.B.C. Valves Incorporated"
-- If we don't fix this, spend/OTIF per vendor is split across 3 rows and
-- "top vendors" rankings are wrong.
--
-- Approach (match -> cluster -> survive):
--   1. NORMALIZE  : lower-case, strip punctuation, drop legal suffixes
--                   (inc, ltd, limited, corp, co, llc ...), collapse spaces.
--   2. MATCH      : candidate pairs = same normalized name (exact) OR
--                   Jaro-Winkler similarity >= 0.93 on normalized name
--                   AND same region (cheap "blocking" rule to avoid false hits).
--   3. CLUSTER    : each vendor maps to the smallest vendor_id it matches
--                   (good enough for small clusters; at scale use connected
--                   components / graph clustering).
--   4. SURVIVE    : the surviving (golden) record = oldest record in the cluster
--                   (earliest created_on, then lowest id). Its attributes win.
-- Outputs:
--   vendor_xref    : source vendor_id -> golden_vendor_id  (the mapping table)
--   golden_vendor  : one clean row per real-world supplier
-- =============================================================================

-- Step 1: NORMALIZE --------------------------------------------------------
CREATE OR REPLACE TABLE stg_vendor_normalized AS
WITH cleaned AS (
    SELECT
        vendor_id,
        vendor_name,
        city,
        region,
        tier,
        created_on,
        -- lower-case, turn everything that is not a letter/digit/space into nothing
        -- ("A.B.C." -> "abc", "P.P.E." -> "ppe"), '&' -> 'and'
        regexp_replace(
            replace(lower(vendor_name), '&', ' and '),
            '[^a-z0-9 ]', '', 'g'
        ) AS name_clean
    FROM raw_vendors
)
SELECT
    *,
    -- remove legal-entity suffixes as whole words, then collapse whitespace
    trim(regexp_replace(
        regexp_replace(name_clean,
            '\b(inc|incorporated|ltd|limited|corp|corporation|co|company|llc)\b', '', 'g'),
        '\s+', ' ', 'g'
    )) AS name_norm
FROM cleaned;

-- Step 2: MATCH (self-join, a < b so each pair is evaluated once) -------------
CREATE OR REPLACE TABLE stg_vendor_match_pairs AS
SELECT
    a.vendor_id                                       AS vendor_id_a,
    b.vendor_id                                       AS vendor_id_b,
    a.vendor_name                                     AS name_a,
    b.vendor_name                                     AS name_b,
    round(jaro_winkler_similarity(a.name_norm, b.name_norm), 3) AS similarity,
    CASE WHEN a.name_norm = b.name_norm THEN 'exact_normalized'
         ELSE 'fuzzy_jaro_winkler' END                 AS match_rule
FROM stg_vendor_normalized a
JOIN stg_vendor_normalized b
  ON a.vendor_id < b.vendor_id
 AND a.region    = b.region                           -- blocking key
WHERE a.name_norm = b.name_norm
   OR jaro_winkler_similarity(a.name_norm, b.name_norm) >= 0.93;

-- Step 3 + 4: CLUSTER and pick SURVIVOR ---------------------------------------
-- Every vendor plus all the vendors it matched (in both directions).
CREATE OR REPLACE TABLE vendor_xref AS
WITH edges AS (
    SELECT vendor_id_a AS vendor_id, vendor_id_b AS matched_id FROM stg_vendor_match_pairs
    UNION ALL
    SELECT vendor_id_b, vendor_id_a FROM stg_vendor_match_pairs
    UNION ALL
    SELECT vendor_id, vendor_id FROM raw_vendors              -- every vendor matches itself
),
candidates AS (
    -- rank the candidates of each vendor: oldest record first, then lowest id
    SELECT
        e.vendor_id,
        e.matched_id,
        ROW_NUMBER() OVER (
            PARTITION BY e.vendor_id
            ORDER BY v.created_on, e.matched_id
        ) AS rn
    FROM edges e
    JOIN raw_vendors v ON v.vendor_id = e.matched_id
)
SELECT
    c.vendor_id                          AS source_vendor_id,
    c.matched_id                         AS golden_vendor_id,
    (c.vendor_id <> c.matched_id)        AS is_duplicate
FROM candidates c
WHERE rn = 1;

-- Golden record = attributes of the survivor; keep a count of merged sources.
CREATE OR REPLACE TABLE golden_vendor AS
SELECT
    v.vendor_id          AS golden_vendor_id,
    v.vendor_name,
    n.name_norm,
    v.city,
    v.region,
    v.tier,
    COUNT(x.source_vendor_id)                         AS source_record_count,
    string_agg(x.source_vendor_id, ', ' ORDER BY x.source_vendor_id) AS source_vendor_ids
FROM raw_vendors v
JOIN stg_vendor_normalized n ON n.vendor_id = v.vendor_id
JOIN vendor_xref x           ON x.golden_vendor_id = v.vendor_id
GROUP BY ALL;

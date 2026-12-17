-- Staging: type the raw extracts and apply the member ID crosswalk.
-- Raw tables (raw_claims, raw_eligibility, raw_providers, raw_crosswalk) are loaded as text by run.py.

DROP TABLE IF EXISTS stg_claims;
CREATE TABLE stg_claims AS
SELECT
    TRIM(c.claim_id)                                AS claim_id,
    CAST(c.line_no AS INTEGER)                      AS line_no,
    COALESCE(TRIM(x.new_member_id), TRIM(c.member_id)) AS member_id,   -- crosswalk old -> new
    TRIM(c.lob)                                     AS claim_lob,
    TRIM(c.service_date)                            AS service_date,
    TRIM(c.received_date)                           AS received_date,
    TRIM(c.rendering_npi)                           AS rendering_npi,
    TRIM(c.icd10_primary)                           AS icd10_primary,
    TRIM(c.cpt)                                     AS cpt,
    CAST(c.billed_amt AS DOUBLE)                    AS billed_amt,
    CAST(c.net_paid AS DOUBLE)                      AS net_paid,
    CAST(c.claim_frequency AS INTEGER)              AS claim_frequency
FROM raw_claims c
LEFT JOIN raw_crosswalk x ON TRIM(c.member_id) = TRIM(x.old_member_id);

DROP TABLE IF EXISTS stg_eligibility;
CREATE TABLE stg_eligibility AS
SELECT
    COALESCE(TRIM(x.new_member_id), TRIM(e.member_id)) AS member_id,  -- crosswalk old -> new
    TRIM(e.lob)                                     AS lob,
    TRIM(e.eff_date)                                AS eff_date,
    COALESCE(NULLIF(TRIM(e.term_date), ''), '9999-12-31') AS term_date
FROM raw_eligibility e
LEFT JOIN raw_crosswalk x ON TRIM(e.member_id) = TRIM(x.old_member_id);

DROP TABLE IF EXISTS stg_providers;
CREATE TABLE stg_providers AS
SELECT
    TRIM(rendering_npi)                             AS rendering_npi,
    TRIM(group_id)                                  AS group_id,
    TRIM(eff_from)                                  AS eff_from,
    COALESCE(NULLIF(TRIM(eff_to), ''), '9999-12-31') AS eff_to
FROM raw_providers;

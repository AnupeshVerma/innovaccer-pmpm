-- Latest version per claim: a claim's version = its latest received_date.
-- Only lines on that latest received_date count (replacement supersedes the whole claim).
-- Void lines (frequency 8) count as zero.
-- Then attach LOB from eligibility on service date and provider group from the roster.

DROP TABLE IF EXISTS int_claims_latest;
CREATE TABLE int_claims_latest AS
SELECT *,
       CASE WHEN claim_frequency = 8 THEN 0 ELSE net_paid END AS paid
FROM (
    SELECT d.*,
           MAX(received_date) OVER (PARTITION BY claim_id) AS latest_received_date
    FROM int_claims_dedup d
) t
WHERE received_date = latest_received_date;

DROP TABLE IF EXISTS fct_claims;
CREATE TABLE fct_claims AS
SELECT
    claim_id, line_no, member_id, claim_lob, service_date, received_date, rendering_npi,
    icd10_primary, cpt, billed_amt, net_paid, claim_frequency, paid,
    COALESCE(elig_lob, 'NO_ELIGIBILITY') AS lob,        -- eligibility is source of truth
    COALESCE(group_id, 'UNASSIGNED')     AS group_id,
    SUBSTR(service_date, 1, 7)           AS service_month
FROM (
    SELECT c.*, e.lob AS elig_lob, p.group_id,
           ROW_NUMBER() OVER (PARTITION BY c.claim_id, c.line_no, c.received_date
                              ORDER BY e.eff_date DESC, p.eff_from DESC) AS rn
    FROM int_claims_latest c
    LEFT JOIN stg_eligibility e
      ON  e.member_id = c.member_id
      AND c.service_date BETWEEN e.eff_date AND e.term_date
    LEFT JOIN stg_providers p
      ON  p.rendering_npi = c.rendering_npi
      AND c.service_date BETWEEN p.eff_from AND p.eff_to
) t
WHERE rn = 1;

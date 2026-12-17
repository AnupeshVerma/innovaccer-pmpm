-- Remove exact duplicate lines (resubmitted identical lines count once).
DROP TABLE IF EXISTS int_claims_dedup;
CREATE TABLE int_claims_dedup AS
SELECT DISTINCT * FROM stg_claims;

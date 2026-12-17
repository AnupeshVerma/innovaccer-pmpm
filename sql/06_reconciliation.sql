-- Bridge from the raw extract total to finance's control total, overall and by service month.
DROP TABLE IF EXISTS recon_amounts;
CREATE TABLE recon_amounts AS
SELECT service_month,
       SUM(raw_amt)        AS raw_amt,
       SUM(dedup_amt)      AS dedup_amt,
       SUM(latest_amt)     AS latest_amt,
       SUM(final_amt)      AS final_amt
FROM (
    SELECT SUBSTR(service_date,1,7) AS service_month, net_paid AS raw_amt,
           0 AS dedup_amt, 0 AS latest_amt, 0 AS final_amt FROM stg_claims
    UNION ALL
    SELECT SUBSTR(service_date,1,7), 0, net_paid, 0, 0 FROM int_claims_dedup
    UNION ALL
    SELECT SUBSTR(service_date,1,7), 0, 0, net_paid, paid FROM int_claims_latest
) t
GROUP BY service_month;

DROP TABLE IF EXISTS recon_bridge;
CREATE TABLE recon_bridge AS
WITH a AS (
    SELECT service_month, raw_amt, dedup_amt, latest_amt, final_amt FROM recon_amounts
    UNION ALL
    SELECT 'Q3 TOTAL', SUM(raw_amt), SUM(dedup_amt), SUM(latest_amt), SUM(final_amt) FROM recon_amounts
)
SELECT service_month, 1 AS step_no, 'Raw extract net_paid (all rows)'                AS step, ROUND(raw_amt, 2) AS amount FROM a
UNION ALL SELECT service_month, 2, 'Less exact duplicate lines',                      ROUND(dedup_amt - raw_amt, 2)   FROM a
UNION ALL SELECT service_month, 3, 'Less superseded earlier claim versions',          ROUND(latest_amt - dedup_amt, 2) FROM a
UNION ALL SELECT service_month, 4, 'Add back voids (voided claim counts as zero)',    ROUND(final_amt - latest_amt, 2) FROM a
UNION ALL SELECT service_month, 5, 'Reconciled paid (pipeline output)',               ROUND(final_amt, 2)             FROM a
UNION ALL SELECT 'Q3 TOTAL', 6, 'Finance control total (Aisha)',                      control_total                   FROM ref_params
UNION ALL SELECT 'Q3 TOTAL', 7, 'Variance (reconciled - control)',
                 ROUND((SELECT final_amt FROM a WHERE service_month = 'Q3 TOTAL') - control_total, 2) FROM ref_params;

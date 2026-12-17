-- Bridge from the raw extracts to finance's control totals (claims, capitation, combined),
-- overall and by service month.
DROP TABLE IF EXISTS recon_amounts;
CREATE TABLE recon_amounts AS
SELECT service_month,
       SUM(raw_amt)    AS raw_amt,
       SUM(dedup_amt)  AS dedup_amt,
       SUM(latest_amt) AS latest_amt,
       SUM(final_amt)  AS final_amt,
       SUM(cap_amt)    AS cap_amt,
       SUM(cap_adj)    AS cap_adj
FROM (
    SELECT SUBSTR(service_date,1,7) AS service_month, net_paid AS raw_amt,
           0 AS dedup_amt, 0 AS latest_amt, 0 AS final_amt, 0 AS cap_amt, 0 AS cap_adj FROM stg_claims
    UNION ALL
    SELECT SUBSTR(service_date,1,7), 0, net_paid, 0, 0, 0, 0 FROM int_claims_dedup
    UNION ALL
    SELECT SUBSTR(service_date,1,7), 0, 0, net_paid, paid, 0, 0 FROM int_claims_latest
    UNION ALL
    SELECT service_month, 0, 0, 0, 0, cap_amount,
           CASE WHEN adjustment_flag = 'Y' THEN cap_amount ELSE 0 END FROM fct_capitation
) t
GROUP BY service_month;

DROP TABLE IF EXISTS recon_bridge;
CREATE TABLE recon_bridge AS
WITH a AS (
    SELECT service_month, raw_amt, dedup_amt, latest_amt, final_amt, cap_amt, cap_adj FROM recon_amounts
    UNION ALL
    SELECT 'Q3 TOTAL', SUM(raw_amt), SUM(dedup_amt), SUM(latest_amt), SUM(final_amt),
           SUM(cap_amt), SUM(cap_adj) FROM recon_amounts
), capfile AS (
    SELECT SUM(cap_amount) AS file_amt,
           SUM(CASE WHEN service_month NOT IN (SELECT service_month FROM ref_months)
                    THEN cap_amount ELSE 0 END) AS out_of_period
    FROM stg_capitation
), t AS (SELECT * FROM a WHERE service_month = 'Q3 TOTAL')
-- Claims component
SELECT service_month, 'CLAIMS' AS component, 1 AS step_no, 'Raw extract net_paid (all rows)' AS step, ROUND(raw_amt, 2) AS amount FROM a
UNION ALL SELECT service_month, 'CLAIMS', 2, 'Less exact duplicate lines',                   ROUND(dedup_amt - raw_amt, 2)    FROM a
UNION ALL SELECT service_month, 'CLAIMS', 3, 'Less superseded earlier claim versions',       ROUND(latest_amt - dedup_amt, 2) FROM a
UNION ALL SELECT service_month, 'CLAIMS', 4, 'Add back voids (voided claim counts as zero)', ROUND(final_amt - latest_amt, 2) FROM a
UNION ALL SELECT service_month, 'CLAIMS', 5, 'Reconciled claims paid',                       ROUND(final_amt, 2)              FROM a
UNION ALL SELECT 'Q3 TOTAL', 'CLAIMS', 6, 'Finance claims control',                          claims_control_total             FROM ref_params
UNION ALL SELECT 'Q3 TOTAL', 'CLAIMS', 7, 'Variance (claims)', ROUND(t.final_amt - p.claims_control_total, 2) FROM t, ref_params p
-- Capitation component
UNION ALL SELECT 'Q3 TOTAL', 'CAPITATION', 8, 'Capitation file total (all rows)',            ROUND(file_amt, 2)               FROM capfile
UNION ALL SELECT 'Q3 TOTAL', 'CAPITATION', 9, 'Less rows with service_month outside Q3',     ROUND(-out_of_period, 2)         FROM capfile
UNION ALL SELECT service_month, 'CAPITATION', 10, 'Of which retro adjustments (adjustment_flag = Y)', ROUND(cap_adj, 2)        FROM a
UNION ALL SELECT service_month, 'CAPITATION', 11, 'Reconciled capitation (by service month)', ROUND(cap_amt, 2)                FROM a
UNION ALL SELECT 'Q3 TOTAL', 'CAPITATION', 12, 'Finance capitation control',                 capitation_control_total         FROM ref_params
UNION ALL SELECT 'Q3 TOTAL', 'CAPITATION', 13, 'Variance (capitation)', ROUND(t.cap_amt - p.capitation_control_total, 2) FROM t, ref_params p
-- Combined
UNION ALL SELECT service_month, 'COMBINED', 14, 'Reconciled total paid (claims + capitation)', ROUND(final_amt + cap_amt, 2)  FROM a
UNION ALL SELECT 'Q3 TOTAL', 'COMBINED', 15, 'Finance total control (claims + capitation)', claims_control_total + capitation_control_total FROM ref_params
UNION ALL SELECT 'Q3 TOTAL', 'COMBINED', 16, 'Variance (total)',
                 ROUND(t.final_amt + t.cap_amt - p.claims_control_total - p.capitation_control_total, 2) FROM t, ref_params p;

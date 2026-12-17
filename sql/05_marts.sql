-- Aggregate outputs only (no member or claim identifiers).
-- PMPM components: claims (net_paid) + capitation. Same denominator: eligibility member-months.
-- PMPM is suppressed (NULL) where a cell has fewer than min_cell_member_months member-months.

DROP TABLE IF EXISTS mart_pmpm_by_lob_month;
CREATE TABLE mart_pmpm_by_lob_month AS
WITH mm AS (
    SELECT lob, service_month, COUNT(*) AS member_months
    FROM fct_member_months GROUP BY lob, service_month
), cl AS (
    SELECT lob, service_month, SUM(paid) AS claims_paid
    FROM fct_claims GROUP BY lob, service_month
), cp AS (
    SELECT lob, service_month, SUM(cap_amount) AS capitation_paid
    FROM fct_capitation GROUP BY lob, service_month
), k AS (   -- keep cost with no matching eligibility visible (NO_ELIGIBILITY)
    SELECT lob, service_month FROM mm
    UNION SELECT lob, service_month FROM cl
    UNION SELECT lob, service_month FROM cp
), j AS (
    SELECT k.lob, k.service_month, rm.status AS month_status,
           COALESCE(mm.member_months, 0)     AS member_months,
           COALESCE(cl.claims_paid, 0)       AS claims_paid,
           COALESCE(cp.capitation_paid, 0)   AS capitation_paid
    FROM k
    LEFT JOIN ref_months rm ON rm.service_month = k.service_month
    LEFT JOIN mm ON mm.lob = k.lob AND mm.service_month = k.service_month
    LEFT JOIN cl ON cl.lob = k.lob AND cl.service_month = k.service_month
    LEFT JOIN cp ON cp.lob = k.lob AND cp.service_month = k.service_month
)
SELECT
    lob, service_month, month_status, member_months,
    ROUND(claims_paid, 2)                        AS claims_paid,
    ROUND(capitation_paid, 2)                    AS capitation_paid,
    ROUND(claims_paid + capitation_paid, 2)      AS total_paid,
    CASE WHEN member_months < p.min_cell_member_months THEN NULL
         ELSE ROUND(claims_paid / member_months, 2) END                     AS claims_pmpm,
    CASE WHEN member_months < p.min_cell_member_months THEN NULL
         ELSE ROUND(capitation_paid / member_months, 2) END                 AS capitation_pmpm,
    CASE WHEN member_months < p.min_cell_member_months THEN NULL
         ELSE ROUND((claims_paid + capitation_paid) / member_months, 2) END AS total_pmpm
FROM j, ref_params p;

DROP TABLE IF EXISTS mart_pmpm_by_lob;
CREATE TABLE mart_pmpm_by_lob AS
WITH g AS (
    SELECT lob, member_months, claims_paid, capitation_paid, month_status FROM mart_pmpm_by_lob_month
    UNION ALL
    SELECT 'TOTAL', member_months, claims_paid, capitation_paid, month_status FROM mart_pmpm_by_lob_month
)
SELECT
    lob,
    SUM(member_months)                                                       AS member_months,
    ROUND(SUM(claims_paid), 2)                                               AS claims_paid,
    ROUND(SUM(capitation_paid), 2)                                           AS capitation_paid,
    ROUND(SUM(claims_paid + capitation_paid), 2)                             AS total_paid,
    ROUND(SUM(claims_paid) / NULLIF(SUM(member_months), 0), 2)               AS claims_pmpm,
    ROUND(SUM(capitation_paid) / NULLIF(SUM(member_months), 0), 2)           AS capitation_pmpm,
    ROUND(SUM(claims_paid + capitation_paid) / NULLIF(SUM(member_months), 0), 2) AS total_pmpm,
    CASE WHEN SUM(CASE WHEN month_status = 'PRELIMINARY' THEN 1 ELSE 0 END) > 0
         THEN 'PRELIMINARY' ELSE 'FINAL' END                                 AS status
FROM g
GROUP BY lob;

-- Restatement: what moved vs the Stage 2 (claims-only) table, by LOB and month.
DROP TABLE IF EXISTS mart_restatement;
CREATE TABLE mart_restatement AS
SELECT lob, service_month, month_status,
       claims_pmpm                           AS prior_pmpm_claims_only,
       total_pmpm                            AS restated_total_pmpm,
       ROUND(total_pmpm - claims_pmpm, 2)    AS pmpm_change,
       capitation_paid                       AS paid_change
FROM mart_pmpm_by_lob_month
UNION ALL
SELECT lob, 'Q3', status, claims_pmpm, total_pmpm,
       ROUND(total_pmpm - claims_pmpm, 2), capitation_paid
FROM mart_pmpm_by_lob;

-- Provider-group cut: no member attribution exists, so the denominator is the LOB's
-- member-months. Group PMPMs within a LOB add up to the LOB PMPM.
DROP TABLE IF EXISTS mart_pmpm_by_lob_group;
CREATE TABLE mart_pmpm_by_lob_group AS
WITH x AS (
    SELECT lob, group_id, paid AS claims_paid, 0 AS capitation_paid FROM fct_claims
    UNION ALL
    SELECT lob, group_id, 0, cap_amount FROM fct_capitation
)
SELECT
    x.lob,
    x.group_id,
    l.member_months                                                    AS lob_member_months,
    ROUND(SUM(x.claims_paid), 2)                                       AS claims_paid,
    ROUND(SUM(x.capitation_paid), 2)                                   AS capitation_paid,
    ROUND(SUM(x.claims_paid + x.capitation_paid), 2)                   AS total_paid,
    ROUND(SUM(x.claims_paid + x.capitation_paid) / NULLIF(l.member_months, 0), 2) AS total_pmpm_contribution,
    ROUND(100.0 * SUM(x.claims_paid + x.capitation_paid) / NULLIF(l.total_paid, 0), 1) AS pct_of_lob_total_paid
FROM x
JOIN mart_pmpm_by_lob l ON l.lob = x.lob
GROUP BY x.lob, x.group_id, l.member_months, l.total_paid;

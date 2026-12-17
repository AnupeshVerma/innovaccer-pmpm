-- Aggregate outputs only (no member or claim identifiers).
-- PMPM is suppressed (NULL) where a cell has fewer than min_cell_member_months member-months.

DROP TABLE IF EXISTS mart_pmpm_by_lob_month;
CREATE TABLE mart_pmpm_by_lob_month AS
WITH mm AS (
    SELECT lob, service_month, COUNT(*) AS member_months
    FROM fct_member_months GROUP BY lob, service_month
), pd AS (
    SELECT lob, service_month, SUM(paid) AS paid
    FROM fct_claims GROUP BY lob, service_month
), k AS (   -- keep cost with no matching eligibility visible (NO_ELIGIBILITY)
    SELECT lob, service_month FROM mm
    UNION
    SELECT lob, service_month FROM pd
)
SELECT
    k.lob,
    k.service_month,
    rm.status                                    AS month_status,
    COALESCE(mm.member_months, 0)                AS member_months,
    ROUND(COALESCE(pd.paid, 0), 2)               AS paid,
    CASE WHEN COALESCE(mm.member_months, 0) < (SELECT min_cell_member_months FROM ref_params)
         THEN NULL
         ELSE ROUND(COALESCE(pd.paid, 0) / mm.member_months, 2) END AS pmpm
FROM k
LEFT JOIN ref_months rm ON rm.service_month = k.service_month
LEFT JOIN mm ON mm.lob = k.lob AND mm.service_month = k.service_month
LEFT JOIN pd ON pd.lob = k.lob AND pd.service_month = k.service_month;

DROP TABLE IF EXISTS mart_pmpm_by_lob;
CREATE TABLE mart_pmpm_by_lob AS
SELECT
    lob,
    SUM(member_months)                                         AS member_months,
    ROUND(SUM(paid), 2)                                        AS paid,
    ROUND(SUM(paid) / NULLIF(SUM(member_months), 0), 2)        AS pmpm,
    CASE WHEN SUM(CASE WHEN month_status = 'PRELIMINARY' THEN 1 ELSE 0 END) > 0
         THEN 'PRELIMINARY' ELSE 'FINAL' END                   AS status
FROM mart_pmpm_by_lob_month
GROUP BY lob
UNION ALL
SELECT
    'TOTAL',
    SUM(member_months),
    ROUND(SUM(paid), 2),
    ROUND(SUM(paid) / NULLIF(SUM(member_months), 0), 2),
    CASE WHEN SUM(CASE WHEN month_status = 'PRELIMINARY' THEN 1 ELSE 0 END) > 0
         THEN 'PRELIMINARY' ELSE 'FINAL' END
FROM mart_pmpm_by_lob_month;

-- Provider-group cut: no member attribution exists, so the denominator is the LOB's
-- member-months. Group PMPMs within a LOB add up to the LOB PMPM.
DROP TABLE IF EXISTS mart_pmpm_by_lob_group;
CREATE TABLE mart_pmpm_by_lob_group AS
SELECT
    c.lob,
    c.group_id,
    l.member_months                                            AS lob_member_months,
    ROUND(SUM(c.paid), 2)                                      AS paid,
    ROUND(SUM(c.paid) / NULLIF(l.member_months, 0), 2)         AS pmpm_contribution,
    ROUND(100.0 * SUM(c.paid) / NULLIF(l.paid, 0), 1)          AS pct_of_lob_paid
FROM fct_claims c
JOIN mart_pmpm_by_lob l ON l.lob = c.lob
GROUP BY c.lob, c.group_id, l.member_months, l.paid;

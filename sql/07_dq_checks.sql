-- Data-quality checks. severity ERROR fails the run (run.py exits non-zero); WARN is reported.
-- Each row: check_name, severity, value, passed (1/0), note.
DROP TABLE IF EXISTS dq_results;
CREATE TABLE dq_results AS
SELECT 'raw_claim_rows' AS check_name, 'INFO' AS severity,
       CAST(COUNT(*) AS DOUBLE) AS value, 1 AS passed, 'Rows in claims extract' AS note
FROM stg_claims
UNION ALL
SELECT 'exact_duplicate_lines_removed', 'WARN', CAST((SELECT COUNT(*) FROM stg_claims) - (SELECT COUNT(*) FROM int_claims_dedup) AS DOUBLE),
       1, 'Identical resubmitted lines, counted once'
UNION ALL
SELECT 'invalid_claim_frequency', 'ERROR', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'claim_frequency must be 1, 7 or 8'
FROM stg_claims WHERE claim_frequency NOT IN (1, 7, 8) OR claim_frequency IS NULL
UNION ALL
SELECT 'void_lines_with_non_negative_paid', 'WARN', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'Voids are expected to carry negative net_paid'
FROM stg_claims WHERE claim_frequency = 8 AND net_paid >= 0
UNION ALL
SELECT 'service_date_outside_q3', 'ERROR', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'Service dates must fall in the reporting period'
FROM stg_claims, ref_params p WHERE service_date < p.period_start OR service_date > p.period_end
UNION ALL
SELECT 'received_after_snapshot', 'ERROR', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'No claim can be received after the snapshot date'
FROM stg_claims, ref_params p WHERE received_date > p.snapshot_date
UNION ALL
SELECT 'received_before_service', 'ERROR', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'received_date earlier than service_date'
FROM stg_claims WHERE received_date < service_date
UNION ALL
SELECT 'claims_with_multiple_versions', 'INFO', CAST(COUNT(*) AS DOUBLE), 1,
       'Claims with more than one received_date (replacement/void/late lines)'
FROM (SELECT claim_id FROM int_claims_dedup GROUP BY claim_id HAVING COUNT(DISTINCT received_date) > 1) t
UNION ALL
SELECT 'final_one_version_per_claim', 'ERROR', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'Claims with >1 version left in final table'
FROM (SELECT claim_id FROM fct_claims GROUP BY claim_id HAVING COUNT(DISTINCT received_date) > 1) t
UNION ALL
SELECT 'final_voids_paid_nonzero', 'ERROR', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'Void lines must contribute zero'
FROM fct_claims WHERE claim_frequency = 8 AND paid <> 0
UNION ALL
SELECT 'voided_claims_in_final', 'INFO', CAST(COUNT(DISTINCT claim_id) AS DOUBLE), 1,
       'Claims whose latest version is a void (paid = 0)'
FROM fct_claims WHERE claim_frequency = 8
UNION ALL
SELECT 'lines_dropped_without_own_later_version', 'WARN', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END,
       'Earlier-dated lines dropped by the whole-claim rule that have no later version of the same line_no, paid = '
       || CAST(ROUND(COALESCE(SUM(net_paid), 0), 2) AS VARCHAR)
FROM int_claims_dedup d
WHERE NOT EXISTS (SELECT 1 FROM int_claims_latest l WHERE l.claim_id = d.claim_id AND l.received_date = d.received_date AND l.line_no = d.line_no)
  AND NOT EXISTS (SELECT 1 FROM int_claims_dedup d2 WHERE d2.claim_id = d.claim_id AND d2.line_no = d.line_no AND d2.received_date > d.received_date)
  AND d.claim_frequency <> 8
UNION ALL
SELECT 'claims_without_eligibility_on_service_date', 'WARN', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'Kept in cost under lob = NO_ELIGIBILITY'
FROM fct_claims WHERE lob = 'NO_ELIGIBILITY'
UNION ALL
SELECT 'claim_lob_differs_from_eligibility', 'WARN', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'Eligibility LOB used'
FROM fct_claims WHERE lob <> 'NO_ELIGIBILITY' AND claim_lob <> lob
UNION ALL
SELECT 'unmatched_rendering_npi', 'WARN', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'Kept in cost under group_id = UNASSIGNED'
FROM fct_claims WHERE group_id = 'UNASSIGNED'
UNION ALL
SELECT 'old_member_ids_remaining', 'ERROR', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'Crosswalk must map every old ID'
FROM (SELECT member_id FROM stg_claims UNION ALL SELECT member_id FROM stg_eligibility) t
WHERE member_id IN (SELECT TRIM(old_member_id) FROM raw_crosswalk)
UNION ALL
SELECT 'crosswalk_ids_mapped_in_eligibility', 'INFO', CAST(COUNT(*) AS DOUBLE), 1,
       'Eligibility spans re-keyed from old to new member ID'
FROM raw_eligibility WHERE TRIM(member_id) IN (SELECT TRIM(old_member_id) FROM raw_crosswalk)
UNION ALL
SELECT 'duplicate_member_months', 'ERROR', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'One member counted at most once per month'
FROM (SELECT member_id, service_month FROM fct_member_months GROUP BY member_id, service_month HAVING COUNT(*) > 1) t
UNION ALL
SELECT 'icd10_missing_dot_format', 'WARN', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'ICD-10 codes stored without the dot (e.g. F329 vs F32.9), no cost impact'
FROM stg_claims WHERE LENGTH(icd10_primary) > 3 AND icd10_primary NOT LIKE '%.%'
UNION ALL
SELECT 'suppressed_small_cells', 'INFO', CAST(COUNT(*) AS DOUBLE), 1,
       'LOB-month cells with PMPM suppressed (< min member-months)'
FROM mart_pmpm_by_lob_month WHERE total_pmpm IS NULL
UNION ALL
SELECT 'capitation_amount_ne_members_x_rate', 'ERROR', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'cap_amount must equal member_count x pmpm_rate'
FROM stg_capitation WHERE ABS(cap_amount - member_count * pmpm_rate) > 0.005
UNION ALL
SELECT 'capitation_rows_outside_period', 'WARN', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END,
       'Excluded (service_month not in Q3), amount = ' || CAST(ROUND(COALESCE(SUM(cap_amount), 0), 2) AS VARCHAR)
FROM stg_capitation WHERE service_month NOT IN (SELECT service_month FROM ref_months)
UNION ALL
SELECT 'capitation_retro_adjustments', 'INFO', CAST(COUNT(*) AS DOUBLE), 1,
       'Adjustment rows applied to their service_month, amount = ' || CAST(ROUND(COALESCE(SUM(cap_amount), 0), 2) AS VARCHAR)
FROM fct_capitation WHERE adjustment_flag = 'Y'
UNION ALL
SELECT 'capitation_duplicate_base_rows', 'ERROR', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'One non-adjustment row per service_month, group, LOB'
FROM (SELECT service_month, group_id, lob FROM stg_capitation WHERE adjustment_flag = 'N'
      GROUP BY service_month, group_id, lob HAVING COUNT(*) > 1) t
UNION ALL
SELECT 'capitation_unknown_group_or_lob', 'WARN', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END, 'Group not in roster or LOB not in eligibility'
FROM fct_capitation
WHERE group_id NOT IN (SELECT group_id FROM stg_providers)
   OR lob NOT IN (SELECT lob FROM stg_eligibility)
UNION ALL
SELECT 'capitation_members_vs_eligibility', 'WARN', CAST(COUNT(*) AS DOUBLE),
       CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END,
       'LOB-months where capitated member_count differs from eligibility member-months (cap roster may lag)'
FROM (SELECT c.lob, c.service_month, SUM(c.member_count) AS cap_members, MAX(m.member_months) AS elig_mm
      FROM fct_capitation c
      LEFT JOIN mart_pmpm_by_lob_month m ON m.lob = c.lob AND m.service_month = c.service_month
      GROUP BY c.lob, c.service_month) t
WHERE cap_members <> COALESCE(elig_mm, 0)
UNION ALL
SELECT 'reconciliation_claims_variance_pct', 'ERROR',
       ROUND(100.0 * ABS(r.amount - p.claims_control_total) / p.claims_control_total, 4),
       CASE WHEN ABS(r.amount - p.claims_control_total) / p.claims_control_total <= p.tolerance_pct / 100.0 THEN 1 ELSE 0 END,
       'Claims vs finance claims control, tolerance ' || CAST(p.tolerance_pct AS VARCHAR) || '%'
FROM recon_bridge r, ref_params p
WHERE r.service_month = 'Q3 TOTAL' AND r.step_no = 5
UNION ALL
SELECT 'reconciliation_capitation_variance_pct', 'ERROR',
       ROUND(100.0 * ABS(r.amount - p.capitation_control_total) / p.capitation_control_total, 4),
       CASE WHEN ABS(r.amount - p.capitation_control_total) / p.capitation_control_total <= p.tolerance_pct / 100.0 THEN 1 ELSE 0 END,
       'Capitation vs finance capitation control, tolerance ' || CAST(p.tolerance_pct AS VARCHAR) || '%'
FROM recon_bridge r, ref_params p
WHERE r.service_month = 'Q3 TOTAL' AND r.step_no = 11
UNION ALL
SELECT 'reconciliation_total_variance_pct', 'ERROR',
       ROUND(100.0 * ABS(r.amount - (p.claims_control_total + p.capitation_control_total))
             / (p.claims_control_total + p.capitation_control_total), 4),
       CASE WHEN ABS(r.amount - (p.claims_control_total + p.capitation_control_total))
                 / (p.claims_control_total + p.capitation_control_total) <= p.tolerance_pct / 100.0 THEN 1 ELSE 0 END,
       'Claims + capitation vs finance reissued total, tolerance ' || CAST(p.tolerance_pct AS VARCHAR) || '%'
FROM recon_bridge r, ref_params p
WHERE r.service_month = 'Q3 TOTAL' AND r.step_no = 14;

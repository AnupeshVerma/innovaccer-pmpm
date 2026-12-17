-- Member-months: a member counts once in a month if enrolled on any day of it.
-- If two spans overlap a month, the span with the latest eff_date sets the LOB.
DROP TABLE IF EXISTS fct_member_months;
CREATE TABLE fct_member_months AS
SELECT member_id, lob, service_month
FROM (
    SELECT e.member_id, e.lob, m.service_month,
           ROW_NUMBER() OVER (PARTITION BY e.member_id, m.service_month ORDER BY e.eff_date DESC) AS rn
    FROM stg_eligibility e
    JOIN ref_months m
      ON e.eff_date <= m.month_end
     AND e.term_date >= m.month_start
) t
WHERE rn = 1;

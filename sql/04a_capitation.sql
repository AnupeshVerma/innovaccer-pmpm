-- Capitation enters PMPM on an incurred basis: by service_month (the coverage month),
-- not payment_month. Retro adjustments (adjustment_flag = Y) restate the month they correct.
-- Rows whose service_month is outside the reporting period are excluded (reported in DQ).
DROP TABLE IF EXISTS fct_capitation;
CREATE TABLE fct_capitation AS
SELECT c.*
FROM stg_capitation c
JOIN ref_months m ON m.service_month = c.service_month;

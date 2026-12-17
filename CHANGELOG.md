# Changelog

## Stage 3: capitation added (finance reissue)
- Loads `capitation.csv`; capitation is a separate PMPM component by LOB, month and group.
- Incurred basis: by `service_month`. Oct prepayment ($240) excluded. Jul retro adjustment (−$40, paid Sep) applied to Jul.
- Reconciliation re-run: claims $35,704.22, capitation $2,915.00, total $38,619.22, all at $0.00 variance.
  Each fails the run if it drifts beyond 0.5%.
- Claims numbers unchanged. Every LOB-month total PMPM rose; see `output/restatement_vs_claims_only.csv`.
- New DQ checks: amount = members × rate, duplicate base rows, out-of-period rows, unknown group/LOB,
  capitated members vs eligibility member-months.

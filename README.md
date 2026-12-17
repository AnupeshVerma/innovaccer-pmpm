# Sierra Vista CHP: Q3 2026 PMPM by LOB (reconciled to finance)

SQL-first pipeline (DuckDB) that turns the claims and eligibility extracts into a
Q3 2026 paid PMPM table by line of business (claims + capitation components) and reconciles it
to finance's reissued control totals.

## Run

```bash
pip install -r requirements.txt
# put claims.csv, eligibility.csv, providers.csv, id_crosswalk.csv, capitation.csv in data/raw/
python run.py
```

The run exits non-zero if any ERROR-level data-quality check fails or if a member/claim ID
appears in an output file. Without duckdb installed it falls back to Python's built-in sqlite3
(the SQL is written to run on both).

The raw extracts are **not committed**: they contain member-level rows, and the brief says no
member-level data in public locations, so they are git-ignored.

## Outputs (`output/`, aggregates only)

| File | Contents |
|---|---|
| `pmpm_by_lob.csv` | **Main table:** LOB, member_months, claims / capitation / total paid and PMPM, status |
| `restatement_vs_claims_only.csv` | What moved vs the Stage 2 claims-only table, by LOB and month |
| `pmpm_by_lob_month.csv` | Same by service month, with FINAL / PRELIMINARY flag |
| `pmpm_by_lob_group.csv` | Provider-group cut (PMPM contribution, % of LOB paid) |
| `reconciliation_bridge.csv` | Raw extract to finance control, step by step, by month |
| `dq_results.csv`, `dq_report.md` | Every check, its result, and the reconciliation |

## Lineage

```
claims.csv ─┐
id_crosswalk ┼─> stg_claims ─> int_claims_dedup ─> int_claims_latest ─┐
            │                  (exact dups out)    (latest version,    │
            │                                       voids = 0)         ├─> fct_claims ─┐
providers ──┼─> stg_providers ─────────────────────────────────────────┘   (+LOB, group) │
capitation ─┼─> stg_capitation ─> fct_capitation (service_month in Q3) ──────────────────────┤
eligibility ┴─> stg_eligibility ─> fct_member_months ───────────────────────────────────┤
                                     (ref_months)                                       v
                         mart_pmpm_by_lob / _month / _group, recon_bridge, dq_results
```

SQL files run in order: `sql/01_staging` → `02_claims_dedup` → `03_claims_final` →
`04_member_months` → `04a_capitation` → `05_marts` → `06_reconciliation` → `07_dq_checks`.

## Assumptions and decisions

| Topic | Decision | Source |
|---|---|---|
| Paid basis | Incurred: service date in Q3, `net_paid`, all versions received by snapshot 2026-12-02 | My call (basis not specified) |
| Duplicates | Exact identical lines counted once | Diego |
| Versions | A claim's version = its latest `received_date`. Only lines on that date count; a replacement supersedes the whole claim | Diego |
| Voids | Freq 8 in the latest version counts as zero | Diego |
| Member IDs | Crosswalk old → new applied to claims and eligibility before anything else | Diego |
| Member-month | Member counts once in a month if enrolled any day of it | My call |
| LOB | From eligibility on service date (claim LOB checked, not used) | Diego lean + my call |
| Provider group | `providers.csv` used as a current snapshot (it may lag monthly). Unmatched NPI → `UNASSIGNED` | My call |
| Group denominator | No member attribution exists, so group PMPM = group paid ÷ LOB member-months (groups add to LOB PMPM) | My call |
| No eligibility | Claim kept in cost under `NO_ELIGIBILITY`, outside the denominator | My call |
| Completeness | FINAL when month_end + 90 days run-out + 30 days adjustment buffer ≤ snapshot. Aug and Sep are PRELIMINARY | Diego + my call |
| Small cells | PMPM suppressed when a cell has < 11 member-months (no formal rule exists) | My call |
| Capitation basis | Separate PMPM component, incurred by `service_month` (coverage month), not `payment_month` | My call, matches finance |
| Capitation denominator | Same eligibility member-months as claims, so claims PMPM + capitation PMPM = total PMPM | My call |
| Retro cap adjustments | `adjustment_flag = Y` rows restate the month they correct (e.g. −$40 paid in Sep for Jul) | My call |
| Out-of-period cap | Rows with service_month outside Q3 excluded (one Oct prepayment, $240) and reported | My call |
| Tolerance | Claims ($35,704.22), capitation ($2,915.00) and combined ($38,619.22) must each be within 0.5%, else the run fails | Diego |

## Findings

Our raw extract sums to $75,596, 2.1× finance's $35,704. The whole gap is data handling:
duplicate lines (−$2,473), superseded claim versions (−$39,138) and voids set to zero
(+$1,719). After these rules the table matches finance to the cent.

Q3 total PMPM (claims + capitation): Commercial $452.11, MA $370.51, total $415.26
(93 member-months); capitation adds $25.00 and $39.05. Aug and Sep are preliminary, and
September is already the highest month.

**Main cost driver: PG-SUMMIT.** It accounts for 48% of paid in both LOBs ($17,192),
contributing $204 PMPM in Commercial and $161 in MA, 2–3× PG-COAST. It has both more
claims and higher paid per claim. The plan should review PG-SUMMIT utilization (lab panels,
office visits, ECGs) and contract rates, after confirming the roster mapping.

**Risk:** the whole-claim version rule drops 54 earlier-dated lines ($32,759) that have no
later version of their own. Confirm this rule with finance before the board.

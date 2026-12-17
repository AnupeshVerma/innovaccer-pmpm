"""Q3 2026 PMPM pipeline for Sierra Vista Community Health Plan.

Run:  python run.py
All business logic lives in sql/*.sql (executed in order). Python only loads files,
sets parameters, exports aggregate outputs and fails loudly on data-quality errors.
Engine: DuckDB. Falls back to Python's built-in sqlite3 if duckdb is not installed.
"""
import csv
import datetime as dt
import glob
import os
import sys

ROOT = os.path.dirname(os.path.abspath(__file__))
RAW = os.path.join(ROOT, "data", "raw")
OUT = os.path.join(ROOT, "output")

# ---- Parameters (decisions documented in README) ----
PARAMS = {
    "period_start": "2026-07-01",
    "period_end": "2026-09-30",
    "snapshot_date": "2026-12-02",
    "claims_control_total": 35704.22,      # Aisha (finance), Q3 claims net_paid
    "capitation_control_total": 2915.00,   # finance reissue, Q3 capitation
    "tolerance_pct": 0.5,
    "min_cell_member_months": 11,     # small-cell suppression
}
RUNOUT_DAYS = 90                      # claims can arrive up to 90 days after service
ADJUSTMENT_BUFFER_DAYS = 30           # replacements/voids keep landing after arrival
MONTHS = [("2026-07", "2026-07-01", "2026-07-31"),
          ("2026-08", "2026-08-01", "2026-08-31"),
          ("2026-09", "2026-09-01", "2026-09-30")]
RAW_FILES = {"raw_claims": "claims.csv", "raw_eligibility": "eligibility.csv",
             "raw_providers": "providers.csv", "raw_crosswalk": "id_crosswalk.csv",
             "raw_capitation": "capitation.csv"}
EXPORTS = {
    "pmpm_by_lob.csv": "SELECT * FROM mart_pmpm_by_lob ORDER BY CASE WHEN lob='TOTAL' THEN 1 ELSE 0 END, lob",
    "pmpm_by_lob_month.csv": "SELECT * FROM mart_pmpm_by_lob_month ORDER BY lob, service_month",
    "pmpm_by_lob_group.csv": "SELECT * FROM mart_pmpm_by_lob_group ORDER BY lob, group_id",
    "reconciliation_bridge.csv": "SELECT * FROM recon_bridge ORDER BY service_month, step_no",
    "restatement_vs_claims_only.csv": "SELECT * FROM mart_restatement ORDER BY lob, service_month",
    "dq_results.csv": "SELECT * FROM dq_results",
}


def connect():
    try:
        import duckdb
        return duckdb.connect(), "duckdb"
    except ImportError:
        import sqlite3
        print("duckdb not installed -> falling back to sqlite3 (pip install duckdb)")
        return sqlite3.connect(":memory:"), "sqlite"


def query(con, sql):
    cur = con.execute(sql)
    cols = [d[0] for d in cur.description]
    return cols, cur.fetchall()


def load_raw(con, engine):
    for table, fname in RAW_FILES.items():
        path = os.path.join(RAW, fname)
        if not os.path.exists(path):
            sys.exit(f"Missing input file: {path}")
        if engine == "duckdb":
            con.execute(f"CREATE TABLE {table} AS SELECT * FROM "
                        f"read_csv('{path}', header=true, all_varchar=true)")
        else:
            with open(path, newline="") as f:
                rows = list(csv.reader(f))
            cols = rows[0]
            con.execute(f"CREATE TABLE {table} ({', '.join(c + ' TEXT' for c in cols)})")
            con.executemany(f"INSERT INTO {table} VALUES ({', '.join('?' * len(cols))})",
                            [[v if v != "" else None for v in r] for r in rows[1:]])


def load_refs(con):
    con.execute("CREATE TABLE ref_params (period_start VARCHAR, period_end VARCHAR, snapshot_date VARCHAR,"
                " claims_control_total DOUBLE, capitation_control_total DOUBLE, tolerance_pct DOUBLE,"
                " min_cell_member_months INTEGER)")
    con.execute("INSERT INTO ref_params VALUES (?, ?, ?, ?, ?, ?, ?)", list(PARAMS.values()))
    con.execute("CREATE TABLE ref_months (service_month VARCHAR, month_start VARCHAR, month_end VARCHAR,"
                " complete_after VARCHAR, status VARCHAR)")
    snap = dt.date.fromisoformat(PARAMS["snapshot_date"])
    for m, start, end in MONTHS:
        complete = dt.date.fromisoformat(end) + dt.timedelta(days=RUNOUT_DAYS + ADJUSTMENT_BUFFER_DAYS)
        status = "FINAL" if complete <= snap else "PRELIMINARY"
        con.execute("INSERT INTO ref_months VALUES (?, ?, ?, ?, ?)",
                    [m, start, end, complete.isoformat(), status])


def run_sql(con):
    for path in sorted(glob.glob(os.path.join(ROOT, "sql", "*.sql"))):
        text = open(path).read()
        # strip comment lines, then run statement by statement
        body = "\n".join(l for l in text.splitlines() if not l.strip().startswith("--"))
        for stmt in [s.strip() for s in body.split(";") if s.strip()]:
            try:
                con.execute(stmt)
            except Exception as e:
                sys.exit(f"SQL error in {os.path.basename(path)}: {e}\n{stmt[:300]}")
        print(f"ran {os.path.basename(path)}")


def export(con):
    os.makedirs(OUT, exist_ok=True)
    for fname, sql in EXPORTS.items():
        cols, rows = query(con, sql)
        with open(os.path.join(OUT, fname), "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(cols)
            w.writerows(rows)


def phi_guard(con):
    """Fail if any member or claim identifier appears in a shared output."""
    _, ids = query(con, "SELECT DISTINCT member_id FROM stg_claims UNION SELECT DISTINCT member_id "
                        "FROM stg_eligibility UNION SELECT DISTINCT TRIM(member_id) FROM raw_eligibility "
                        "UNION SELECT DISTINCT TRIM(claim_id) FROM raw_claims")
    ids = {r[0] for r in ids if r[0]}
    leaks = []
    for path in glob.glob(os.path.join(OUT, "*")):
        text = open(path).read()
        leaks += [f"{os.path.basename(path)}" for i in ids if i in text]
    return sorted(set(leaks))


def md_table(cols, rows):
    fmt = lambda v: "" if v is None else (f"{v:,.2f}" if isinstance(v, float) else str(v))
    lines = ["| " + " | ".join(cols) + " |", "|" + "---|" * len(cols)]
    lines += ["| " + " | ".join(fmt(v) for v in r) + " |" for r in rows]
    return "\n".join(lines)


def write_report(con, engine, leaks):
    sections = [
        "# Data-quality & reconciliation report",
        f"Generated by `python run.py` (engine: {engine}). Snapshot {PARAMS['snapshot_date']}, "
        f"period {PARAMS['period_start']} to {PARAMS['period_end']}. Aggregates only; no member or claim IDs.",
        "## 1. Reconciliation to finance (reissued Q3: claims + capitation)",
        md_table(*query(con, "SELECT component, step_no, step, amount FROM recon_bridge "
                             "WHERE service_month = 'Q3 TOTAL' ORDER BY step_no")),
        "### Bridge by service month",
        md_table(*query(con, "SELECT service_month, component, step, amount FROM recon_bridge "
                             "WHERE service_month <> 'Q3 TOTAL' ORDER BY service_month, step_no")),
        "### What moved vs the claims-only table (PMPM)",
        md_table(*query(con, "SELECT * FROM mart_restatement ORDER BY lob, service_month")),
        "## 2. Checks run (ERROR fails the run)",
        md_table(*query(con, "SELECT check_name, severity, value, "
                             "CASE WHEN passed = 1 THEN 'PASS' ELSE 'FLAG' END AS result, note FROM dq_results")),
        "## 3. Month completeness",
        md_table(*query(con, "SELECT service_month, complete_after, status FROM ref_months")),
        f"Rule: month is FINAL once month_end + {RUNOUT_DAYS} days run-out + {ADJUSTMENT_BUFFER_DAYS} days "
        "adjustment buffer is on or before the snapshot. Aug and Sep are PRELIMINARY (agrees with Diego).",
        "## 4. PHI guard",
        "PASS: no member or claim identifiers found in output files." if not leaks
        else f"FAIL: identifiers found in {leaks}",
    ]
    with open(os.path.join(OUT, "dq_report.md"), "w") as f:
        f.write("\n\n".join(sections) + "\n")


def main():
    con, engine = connect()
    load_raw(con, engine)
    load_refs(con)
    run_sql(con)
    export(con)
    leaks = phi_guard(con)
    write_report(con, engine, leaks)

    print("\nPMPM by LOB")
    print(md_table(*query(con, EXPORTS["pmpm_by_lob.csv"])))
    _, failed = query(con, "SELECT check_name, value FROM dq_results WHERE severity = 'ERROR' AND passed = 0")
    if failed or leaks:
        for name, value in failed:
            print(f"DQ ERROR: {name} = {value}")
        if leaks:
            print(f"PHI ERROR: identifiers in {leaks}")
        sys.exit(1)
    print("\nAll ERROR-level checks passed. Outputs in ./output")


if __name__ == "__main__":
    main()

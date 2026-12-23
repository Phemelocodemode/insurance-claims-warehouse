"""Load the monthly files that are not in yet, and run the stored procedures for each month.

python pipeline/load.py --fresh            drop the database and start again
python pipeline/load.py --until 2026-06    only files up to that month
"""
import argparse
import csv
import json
import time

from db import DB, ROOT, connect, run_script

RAW = ROOT / "data" / "raw"
FEEDS = ["policy_changes", "debit_orders", "claims", "claim_movements", "investigations"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--fresh", action="store_true")
    ap.add_argument("--until", default="9999-12")
    args = ap.parse_args()

    cur = connect("master").cursor()
    exists = cur.execute("select db_id(?)", DB).fetchone()[0]
    if exists and args.fresh:
        cur.execute(f"alter database {DB} set single_user with rollback immediate; drop database {DB}")
        exists = None
    if not exists:
        cur.execute(f"create database {DB}")
        cur.execute(f"alter database {DB} set recovery simple")
    con = connect()
    cur = con.cursor()
    if not exists:
        run_script(cur, ROOT / "sql" / "01_tables.sql")
    for f in sorted((ROOT / "sql").glob("*.sql"))[1:]:   # procedures and views: always the latest version
        run_script(cur, f)

    loaded = {tuple(r) for r in cur.execute("select feed, file_month from ops.files_loaded").fetchall()}
    months = sorted({f.stem[-7:] for f in (RAW / "policy_changes").glob("*.csv")})
    for month in [m for m in months if m <= args.until]:
        new = [f for f in FEEDS if (f, month) not in loaded and (RAW / f / f"{f}_{month}.csv").exists()]
        if not new:
            continue
        t = time.time()
        for feed in new:
            with open(RAW / feed / f"{feed}_{month}.csv", encoding="utf-8", newline="") as fh:
                cols, *rows = csv.reader(fh)
            cur.execute(f"delete from bronze.{feed} where file_month = ?", month)   # half a load from a crash
            # the whole file goes over as one JSON text: one trip, and it works on any SQL Server
            shape = ", ".join(f"{c} nvarchar(50) '$[{i}]'" for i, c in enumerate(cols))
            cur.execute(f"insert bronze.{feed} ({', '.join(cols)}, file_month) select *, ? from openjson(?) with ({shape})", month, json.dumps(rows))
            cur.execute("insert ops.files_loaded (feed, file_month, row_count) values (?, ?, ?)", feed, month, len(rows))
        cur.execute("exec ops.run_month ?", month)
        while cur.nextset():
            pass
        print(f"{month}: {len(new)} files, {time.time() - t:.1f}s", flush=True)
    con.close()


if __name__ == "__main__":
    main()

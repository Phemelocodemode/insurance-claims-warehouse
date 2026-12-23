"""Is the database right? Compare it with what the generator knows, then run a month twice to prove nothing doubles."""
import csv
import json
import sys

from db import ROOT, connect

RAW = ROOT / "data" / "raw"
TOTALS = """select (select count(*) from gold.fct_claim), (select sum(cost) from gold.fct_claim), (select count(*) from gold.fct_claim_movement), (select count(*) from gold.fct_premium),
    (select sum(amount_paid) from gold.fct_premium), (select sum(convert(int, is_bounced)) from gold.fct_premium), (select count(*) from gold.dim_policy where is_current = 1),
    (select count(*) from gold.dim_policy where status = 'LAPSED'), (select count(*) from gold.dim_policy where status = 'CANCELLED'), (select count(*) from gold.dim_policy),
    (select count(*) from ops.rejected_rows where feed = 'claims'), (select sum(repeated) from ops.load_audit), (select count(*) from gold.claim_flag), (select sum(estimated_cost) from gold.claim_estimate)"""
NAMES = ["claims", "incurred", "movements", "debits", "premium_paid", "debits_bounced_known", "policies", "lapsed", "cancelled", "policy_changes", "ghost_claims", "movements_duplicated"]


def main():
    cur, bad = connect().cursor(), 0
    truth = json.loads((RAW / "manifest.json").read_text())
    before = [float(v) for v in cur.execute(TOTALS).fetchone()]
    for name, got in zip(NAMES, before):
        ok = abs(got - truth[name]) < 0.01
        bad += not ok
        print(f"{'ok ' if ok else 'BAD'} {name}: {got:,.2f}, expected {truth[name]:,}")

    # the estimate for the newest three months, against their true final cost (which the pipeline never sees)
    key = {(r["product"], r["loss_month"]): float(r["cost"]) for r in csv.DictReader(open(RAW / "answer_key.csv", encoding="utf-8"))}
    rows = cur.execute("""select product, convert(char(7), loss_month, 126), cost_so_far, estimated_cost from gold.claim_estimate e join gold.dim_product p on p.product_key = e.product_key
                          where as_at_month = (select max(as_at_month) from gold.claim_estimate) and months_old <= 2""").fetchall()
    real, shown, est = sum(key.get((r[0], r[1]), 0) for r in rows), float(sum(r[2] for r in rows)), float(sum(r[3] for r in rows))
    ok = abs(est - real) < abs(shown - real) / 2
    bad += not ok
    print(f"{'ok ' if ok else 'BAD'} newest three months: R{shown / 1e6:.1f}m reported so far, R{est / 1e6:.1f}m estimated, R{real / 1e6:.1f}m in the end")

    last = cur.execute("select max(file_month) from ops.files_loaded").fetchone()[0]
    cur.execute("exec ops.run_month ?", last)
    while cur.nextset():
        pass
    after = [float(v) for v in cur.execute(TOTALS).fetchone()]
    same = all(abs(a - b) < 0.01 for a, b in zip(before, after))
    bad += not same
    print(f"{'ok ' if same else 'BAD'} running {last} again changes nothing")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()

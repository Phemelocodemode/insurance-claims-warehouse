"""Make synthetic data for an invented South African insurer: policies, debit orders and claims.

Everything here is made up: customers, brokers, repair costs. The mess is on purpose, because the SQL has to fix it:
  * the policy system sends only what changed, so history has to be rebuilt from the changes
  * a debit order can bounce weeks after it was reported as paid
  * claims arrive late, and their cost keeps changing after they arrive
  * amounts come as 1234.50, R1 234,50 or 1234,50, claim dates as day/month/year, policy numbers in two styles
Simplified on purpose: cover starts on the 1st of a month and each debit order pays for that month.
Same seed -> same data.
"""
import json
import shutil
from pathlib import Path

import numpy as np
import pandas as pd

SEED = 2031
MONTHS = pd.period_range("2025-01", "2026-11", freq="M")
N_START, N_JOIN = 16000, 800           # policies on the books at the start, and new ones each month
RAW = Path(__file__).resolve().parent.parent / "data" / "raw"

PROVINCES = {"Gauteng": 0.36, "KwaZulu-Natal": 0.18, "Western Cape": 0.17, "Eastern Cape": 0.09, "Limpopo": 0.06,
             "Mpumalanga": 0.06, "North West": 0.04, "Free State": 0.03, "Northern Cape": 0.01}
# share, usual premium a month, cover as a multiple of the premium, claims a year, usual claim (rand, or share of cover)
PRODUCTS = {
    "Car": (0.30, 1100, 230, 0.165, 46000),
    "Household": (0.18, 420, 900, 0.095, 21000),
    "Funeral": (0.34, 210, 190, 0.030, None),   # pays the full cover
    "Phone": (0.18, 150, 95, 0.150, 7000),
}
CHANNELS = {"Broker": 0.38, "Call centre": 0.27, "Online": 0.22, "Bank partner": 0.13}
MISS = {"Broker": 0.040, "Call centre": 0.065, "Online": 0.045, "Bank partner": 0.018}   # share of debit orders that bounce
BAD_BROKERS = ("B07", "B15")           # sell a lot, but to people who stop paying
CAUSES = {"Car": ["Accident", "Theft", "Windscreen"], "Household": ["Burglary", "Burst geyser", "Storm"],
          "Funeral": ["Death"], "Phone": ["Theft", "Broken screen"]}


def main():
    rng = np.random.default_rng(SEED)
    T, n = len(MONTHS), N_START + N_JOIN * (len(MONTHS) - 1)
    first_day = MONTHS.to_timestamp()
    end = MONTHS[-1].end_time.normalize()
    pick = lambda d, size: rng.choice(list(d), size, p=np.array(list(d.values())) / sum(d.values()))

    # ---------- policies ----------
    prods = list(PRODUCTS)
    product = rng.choice(prods, n, p=[v[0] for v in PRODUCTS.values()])
    base_prem, mult, freq, usual = (np.array([PRODUCTS[p][i] or 0 for p in product], float) for i in (1, 2, 3, 4))
    channel, province = pick(CHANNELS, n), pick(PROVINCES, n)
    brokers = [f"B{i:02d}" for i in range(1, 25)]
    weight = np.array([3.0 if b in BAD_BROKERS else 1.0 for b in brokers]) * rng.lognormal(0, 0.4, 24)
    broker = np.where(channel == "Broker", rng.choice(brokers, n, p=weight / weight.sum()), "")
    bad = np.isin(broker, BAD_BROKERS)
    premium = np.round(base_prem * rng.lognormal(0, 0.35, n), 2)
    cover = np.round(premium * mult * rng.lognormal(0, 0.18, n), -3)
    # a third of customers hold more than one policy
    customer = np.where(rng.random(n) < 0.33, rng.integers(1, n // 2, n), np.arange(n) + n)
    start = np.where(np.arange(n) < N_START, -rng.integers(0, 36, n), 0)
    start[N_START:] = np.repeat(np.arange(1, T), N_JOIN)
    pay_risk = np.array([MISS[c] for c in channel]) * rng.gamma(0.6, 1 / 0.6, n) * np.where(bad, 3.2, 1.0)
    claim_risk = freq * rng.gamma(2, 0.5, n) * np.where(bad, 1.35, 1.0) * np.where((product == "Phone") & (channel == "Online"), 1.7, 1.0)

    # ---------- planned dishonest claims ----------
    crook = np.full(n, "", dtype=object)
    young = np.nonzero((start >= 1) & (start < T - 1) & (product != "Funeral"))[0]
    crook[rng.choice(young, 130, replace=False)] = "new policy"
    rest = np.nonzero((crook == "") & (start < T - 4) & (product != "Funeral"))[0]
    crook[rng.choice(rest, 110, replace=False)] = "cover raised"
    rest = np.nonzero((crook == "") & (start < T - 2) & np.isin(product, ["Car", "Household"]))[0]
    ring = rng.choice(rest, 72, replace=False)
    crook[ring] = "ring"
    ring_account = dict(zip(ring, np.repeat([f"9{x:09d}" for x in rng.integers(0, 10**9, 9)], 8)))
    when = {i: int(rng.integers(max(start[i], 0) + (0 if crook[i] == "new policy" else 1), T)) for i in np.nonzero(crook != "")[0]}
    for i in when:
        if crook[i] == "new policy":
            when[i] = max(start[i], 0)

    # ---------- month by month ----------
    active, streak = np.zeros(n, bool), np.zeros(n, int)
    changes, debits, claims = [], [], []
    dim = MONTHS.days_in_month.to_numpy()

    def change(who, month, day, status, why):
        changes.append(pd.DataFrame(dict(i=who, k=month, eff=first_day[month] + pd.to_timedelta(day, unit="D") if month < T else end + pd.Timedelta(days=1),
                                         status=status, why=why, premium=premium[who], cover=cover[who])))

    for t in range(T):
        new = np.nonzero(start == t if t else start <= 0)[0]
        active[new] = True
        change(new, t, 0, "ACTIVE", "New" if t else "Opening book")
        # yearly increase
        age = t - start
        up = np.nonzero(active & (age > 0) & (age % 12 == 0))[0]
        up = up[start[up] != t]
        if t:
            premium[up] = np.round(premium[up] * rng.uniform(1.06, 1.15, len(up)), 2)
            change(up, t, 0, "ACTIVE", "Yearly increase")
        # debit orders: January is the hardest month
        on = np.nonzero(active)[0]
        season = {0: 1.7, 1: 1.25, 11: 1.15}.get(MONTHS[t].month - 1, 1.0)
        miss = rng.random(len(on)) < np.minimum(pay_risk[on] * season * np.where(streak[on] > 0, 5, 1), 0.85)
        late = miss & (rng.random(len(on)) < 0.30)   # looked paid at first, bounced later
        debits.append(pd.DataFrame(dict(i=on, k=t, amount=premium[on], miss=miss, late=late)))
        streak[on] = np.where(miss, streak[on] + 1, 0)
        unpaid = np.zeros(n, bool)
        unpaid[on] = miss

        # some people raise their cover during the month (most of them honestly)
        raised = on[rng.random(len(on)) < 0.006]
        raised = raised[crook[raised] == ""]
        cheats = np.array([i for i, m in when.items() if m == t and crook[i] == "cover raised" and active[i]], int)
        raised = np.concatenate([raised, cheats])
        day = np.concatenate([rng.integers(1, 27, len(raised) - len(cheats)), rng.integers(1, 8, len(cheats))])
        f = np.where(np.isin(raised, cheats), rng.uniform(1.3, 1.9, len(raised)), rng.uniform(1.05, 1.6, len(raised)))
        cover[raised] = np.round(cover[raised] * f, -3)
        premium[raised] = np.round(premium[raised] * (1 + (f - 1) * 0.6), 2)
        for d in np.unique(day):
            change(raised[day == d], t, int(d), "ACTIVE", "Cover raised")

        # honest claims
        hail = (MONTHS[t] == pd.Period("2025-11")) & (province == "Gauteng") & np.isin(product, ["Car", "Household"])
        lam = claim_risk / 12 * np.where(hail, 2.6, 1.0) * (1 + 0.15 * ((product == "Car") & (MONTHS[t].month in (4, 12))))
        count = rng.poisson(np.where(active, lam, 0))
        count = np.where(product == "Funeral", np.minimum(count, 1), count)
        for i in np.repeat(np.arange(n), count):
            claims.append((i, t, int(rng.integers(0, dim[t])), "", unpaid[i], bool(hail[i])))
        # dishonest claims
        for i, m in when.items():
            if m == t and active[i]:
                kind = crook[i]
                d = int(rng.integers(3, 28)) if kind != "cover raised" else int(day[list(raised).index(i)] + rng.integers(2, 20))
                claims.append((i, t, min(d, dim[t] - 1), kind, unpaid[i], False))

        # leaving: three bounced debit orders in a row, or cancelled by the customer
        lapse = active & (streak >= 3)
        quit_ = active & ~lapse & (rng.random(n) < 0.007 * np.where((age > 0) & (age % 12 == 0), 3.0, 1.0) * np.where(product == "Phone", 1.6, 1.0))
        for who, status, why in ((lapse, "LAPSED", "3 debit orders missed"), (quit_, "CANCELLED", "Customer cancelled")):
            who = np.nonzero(who)[0]
            eff = first_day[t] + pd.offsets.MonthBegin(1)
            changes.append(pd.DataFrame(dict(i=who, k=t, eff=eff, status=status, why=why, premium=premium[who], cover=cover[who])))
            active[who] = False
        # a funeral policy ends when it pays out
        dead = np.unique([c[0] for c in claims if c[1] == t and product[c[0]] == "Funeral" and not c[4]]).astype(int)
        dead = dead[active[dead]]
        changes.append(pd.DataFrame(dict(i=dead, k=t, eff=first_day[t] + pd.offsets.MonthBegin(1), status="CLAIMED", why="Paid out", premium=premium[dead], cover=cover[dead])))
        active[dead] = False

    # ---------- what each claim costs, and how that becomes known ----------
    c = pd.DataFrame(claims, columns=["i", "t", "day", "kind", "unpaid", "hail"])
    c["loss"] = first_day[c.t] + pd.to_timedelta(c.day, unit="D")
    c = c.sort_values(["loss", "i"], kind="stable").reset_index(drop=True)
    m = len(c)
    p = product[c.i]
    # cover and premium as they were on the day of the loss
    ch = pd.concat(changes, ignore_index=True)
    ch = ch.sort_values(["eff", "i"], kind="stable").reset_index(drop=True)
    at = pd.merge_asof(c[["i", "loss"]].reset_index(), ch[["i", "eff", "cover"]], left_on="loss", right_on="eff", by="i").set_index("index").sort_index()
    cov = at.cover.to_numpy()
    size = usual[c.i] * (cov / np.maximum(base_prem[c.i] * mult[c.i], 1)) ** 0.5 * rng.lognormal(-0.30, 0.78, m)
    size = np.where(c.hail, size * 0.75, size)
    size = np.where(c.kind == "cover raised", cov * rng.uniform(0.75, 1.0, m), size)
    size = np.where(np.isin(c.kind, ["new policy", "ring"]), size * 1.6, size)
    final = np.round(np.where(p == "Funeral", cov, np.minimum(np.maximum(size, 400), cov)), 2)
    padded = (c.kind == "") & (p != "Funeral") & (rng.random(m) < 0.02)      # honest loss, padded bill: nothing gives it away
    c.loc[padded, "kind"] = "padded"
    slow = {"Car": (0.42, 48), "Household": (0.30, 40), "Funeral": (0.35, 45), "Phone": (0.15, 18)}
    p_slow, d_slow = (np.array([slow[x][j] for x in p], float) for j in (0, 1))
    wait = np.where(rng.random(m) < p_slow, 4 + rng.gamma(1.4, d_slow / 1.4), rng.gamma(1.5, 2.2, m)).astype(int)
    c["reported"] = c.loss + pd.to_timedelta(wait, unit="D")
    # the first estimate is usually too low, most of all for cars: hidden damage, storage and tow costs
    low = np.array([{"Car": 0.70, "Household": 0.85, "Funeral": 1.0, "Phone": 0.98}[x] for x in p])
    est0 = np.round(np.where(p == "Funeral", final, final * low * rng.lognormal(0, 0.22, m)), 2)
    rejected = (rng.random(m) < 0.07) | c.unpaid.to_numpy()
    to_fix = np.array([{"Car": 55, "Household": 35, "Funeral": 4, "Phone": 7}[x] for x in p])
    d1 = (rng.gamma(2, to_fix / 2)).astype(int) + 1
    d2 = d1 + (rng.gamma(2, to_fix / 2.5)).astype(int) + 1
    two = (p == "Car") & (final > 30000) & ~rejected
    mv = [pd.DataFrame(dict(c=c.index, date=c.reported, type="ESTIMATE", amount=est0))]
    rj = np.nonzero(rejected)[0]
    mv.append(pd.DataFrame(dict(c=rj, date=(c.reported + pd.to_timedelta(d1, unit="D"))[rj], type="ESTIMATE", amount=-est0[rj])))
    ok = np.nonzero(~rejected)[0]
    rev = np.round(final - est0, 2)
    mv.append(pd.DataFrame(dict(c=ok, date=(c.reported + pd.to_timedelta(d1, unit="D"))[ok], type="ESTIMATE", amount=rev[ok])))
    part = np.where(two, np.round(final * 0.6, 2), final)
    for who, dd, amt in ((ok, d2, part), (np.nonzero(two)[0], d2 + 21, np.round(final - part, 2))):
        for kind_, sign in (("PAYMENT", 1), ("ESTIMATE", -1)):
            mv.append(pd.DataFrame(dict(c=who, date=(c.reported + pd.to_timedelta(dd, unit="D"))[who], type=kind_, amount=sign * amt[who])))
    mv = pd.concat(mv, ignore_index=True)
    mv = mv[mv.amount.round(2) != 0].sort_values(["date", "c", "type"], kind="stable").reset_index(drop=True)

    # the answer key: what every month really cost in the end. Used in checks only, never by the pipeline.
    truth = pd.DataFrame(dict(product=p, loss_month=MONTHS.strftime("%Y-%m").to_numpy()[c.t], cost=np.where(rejected, 0, final)))
    truth = truth.groupby(["product", "loss_month"], as_index=False).cost.sum().round(2)

    # ---------- write, one file a month ----------
    if RAW.exists():
        shutil.rmtree(RAW)
    label = MONTHS.strftime("%Y-%m").to_numpy()
    pol = np.array([f"P{x:07d}" for x in range(1, n + 1)])

    def style(ids):   # the claims system writes p-0001234, sometimes with a space
        r = rng.random(len(ids))
        return np.where(r < 0.7, ids, np.where(r < 0.9, [f"p-{x[1:]}" for x in ids], [f" {x}" for x in ids]))

    def rand(x, share=0.12):
        x = np.asarray(x, float)
        a = [f"{v:.2f}" for v in x]
        r = rng.random(len(x))
        b = [("-" if v < 0 else "") + "R" + f"{abs(v):,.2f}".replace(",", " ").replace(".", ",") for v in x]
        return np.where(r < 1 - share, a, np.where(r < 1 - share / 2, b, [v.replace(".", ",") for v in a]))

    def write(feed, df, month):
        (RAW / feed).mkdir(parents=True, exist_ok=True)
        for k_, g in df.groupby(month):
            g.drop(columns=month).to_csv(RAW / feed / f"{feed}_{label[int(k_)]}.csv", index=False)

    spell = {"Car": ["Car", "CAR", "Motor"], "Household": ["Household", "HOUSEHOLD", "House contents"], "Funeral": ["Funeral", "FUNERAL", "Funeral plan"], "Phone": ["Phone", "PHONE", "Cellphone"]}
    q = pd.DataFrame(dict(
        policy_no=pol[ch.i], customer_id=[f"C{x:06d}" for x in customer[ch.i]], product=[spell[x][j] for x, j in zip(product[ch.i], rng.choice(3, len(ch), p=[0.86, 0.07, 0.07]))],
        channel=channel[ch.i], broker_code=broker[ch.i], province=province[ch.i],
        start_date=[(MONTHS[0].to_timestamp() + pd.DateOffset(months=int(s))).strftime("%Y-%m-%d") for s in start[ch.i]],
        effective_date=np.where(ch.why == "Opening book", "2025-01-01", ch.eff.dt.strftime("%Y-%m-%d")), status=ch.status, change_reason=ch.why,
        monthly_premium=rand(ch.premium), cover_amount=[f"{x:.0f}" for x in ch.cover], k=ch.k))
    write("policy_changes", q, "k")

    d = pd.concat(debits, ignore_index=True)
    d["debit_id"] = [f"D{x:08d}" for x in range(1, len(d) + 1)]
    why = rng.choice(["Insufficient funds", "Payment stopped", "Account closed"], len(d), p=[0.82, 0.13, 0.05])
    first = pd.DataFrame(dict(debit_id=d.debit_id, policy_no=pol[d.i], due_date=first_day[d.k].strftime("%Y-%m-%d"), amount=rand(d.amount),
                              status=np.where(d.miss & ~d.late, "RETURNED", "PAID"), return_reason=np.where(d.miss & ~d.late, why, ""), k=d.k))
    again = first[d.late & (d.k < T - 1)].copy()   # the bounce arrives in next month's file
    again["status"], again["return_reason"], again["k"] = "RETURNED", why[again.index], again.k + 1
    write("debit_orders", pd.concat([first, again], ignore_index=True), "k")

    k_of = lambda s: (s.dt.year - 2025) * 12 + s.dt.month - 1
    c["claim_no"] = [f"CL{x:06d}" for x in range(1, m + 1)]
    account = np.array([f"1{x:09d}" for x in rng.integers(0, 10**9, n)])[customer[c.i] % n]   # one bank account per customer
    c["account"] = [ring_account.get(i, a) if kd == "ring" else a for i, a, kd in zip(c.i, account, c.kind)]
    family = rng.random(m) < 0.012   # honest: paid to a shared family or panel beater account
    c.loc[family, "account"] = rng.choice([f"2{x:09d}" for x in range(20)], family.sum())
    cause = [rng.choice(CAUSES[x]) if not h else "Hail" for x, h in zip(p, c.hail)]
    known = c.reported <= end
    cl = pd.DataFrame(dict(claim_no=c.claim_no, policy_no=style(pol[c.i]), loss_date=c.loss.dt.strftime("%d/%m/%Y"), reported_date=c.reported.dt.strftime("%d/%m/%Y"),
                           cause=cause, pay_to_account=c.account, k=k_of(c.reported)))[known]
    ghost = cl.sample(14, random_state=5).copy()   # claims on policies that don't exist
    ghost["claim_no"], ghost["policy_no"] = [f"CL9{x:05d}" for x in range(len(ghost))], [f"P99{x:05d}" for x in range(len(ghost))]
    write("claims", pd.concat([cl, ghost], ignore_index=True), "k")

    mv["movement_id"] = [f"M{x:07d}" for x in range(1, len(mv) + 1)]
    mk = mv.date <= end
    mo = pd.DataFrame(dict(movement_id=mv.movement_id, claim_no=c.claim_no.to_numpy()[mv.c], movement_date=mv.date.dt.strftime("%d/%m/%Y"), movement_type=mv.type,
                           amount=rand(mv.amount), k=k_of(mv.date)))[mk]
    dup = mo[(rng.random(len(mo)) < 0.008) & (mo.k < T - 1)].copy()   # sent again next month
    dup["k"] += 1
    write("claim_movements", pd.concat([mo, dup], ignore_index=True), "k")

    # investigators' results, about two months later. In real life only some claims get investigated; here every one is.
    guilty = c.kind != ""
    done = c.reported + pd.to_timedelta(rng.integers(30, 75, m), unit="D")
    iv = pd.DataFrame(dict(claim_no=c.claim_no, result=np.where(guilty, "DISHONEST", "HONEST"), closed_date=done.dt.strftime("%d/%m/%Y"), k=k_of(done)))[done <= end]
    write("investigations", iv, "k")

    truth.to_csv(RAW / "answer_key.csv", index=False)
    kinds = c.kind[known].value_counts().to_dict()
    manifest = dict(policies=n, policy_changes=len(ch), debits=len(d), debits_bounced_known=int((d.miss & ~(d.late & (d.k == T - 1))).sum()), debits_resent=len(again),
                    claims=int(known.sum()), ghost_claims=len(ghost), claims_not_reported_yet=int((~known).sum()), movements=int(mk.sum()), movements_duplicated=len(dup),
                    incurred=round(float(mv.amount[mk].sum()), 2), premium_paid=round(float(d.amount[~(d.miss & ~(d.late & (d.k == T - 1)))].sum()), 2),
                    lapsed=int((ch.status == "LAPSED").sum()), cancelled=int((ch.status == "CANCELLED").sum()), kinds={k_ or "honest": int(v) for k_, v in kinds.items()})
    (RAW / "manifest.json").write_text(json.dumps(manifest, indent=2))
    print(json.dumps(manifest, indent=1))
    paid = d[~d.miss].groupby(product[d.i[~d.miss]]).amount.sum()
    print((truth.groupby("product").cost.sum() / paid).round(3))


if __name__ == "__main__":
    main()

# Insurance claims: which cover loses money, who stops paying, and which claims need a second look?

A SQL Server data warehouse for a made-up South African insurer. It takes 23 months of messy policy, debit order and
claims files (about 590,000 rows), cleans them with stored procedures into a star schema, and answers three questions
the claims, finance and sales teams would ask.

**The data is synthetic.** `pipeline/generate.py` invents every customer, broker, policy and claim. No real insurer or
person is involved. Built with AI assistance (Claude Code).

## The main findings

**1. New months always look cheaper than they are.** People report claims late, and first repair quotes are too low.
October and November 2026 show R43 in claims for every R100 of premium. They should end up near R63.

| Method | Average miss, 15 past month ends | Worst miss |
|---|---|---|
| Count only what was reported | R15.7 per R100 | R19.2 |
| With the forecast | R2.1 per R100 | R4.6 |

**2. The first debit order tells you who will leave.** If it bounces, 42% stop paying within six months. If it goes
through, 4% do. That is about 44 new customers a month: a short list to phone in week one.

**3. Three warning signs catch 79% of dishonest claims by checking 11% of all claims.** A fourth sign that sounds
sensible, "third claim in 12 months", was right only 3% of the time. That is worse than picking claims at random (8%).

![Power BI: what it costs](docs/report-page-1.png)

All query results: [analysis/results.md](analysis/results.md)

## How it works

```
monthly CSV files -> bronze (all text) -> silver (cleaned, typed) -> gold (star schema, forecast, flags) -> report views -> Power BI
     Python                        T-SQL stored procedures, SQL Server 2022
```

| Schema | What is in it |
|---|---|
| `bronze` | Each file as it came, loaded once |
| `silver` | Rand amounts in three formats become numbers, two policy number styles become one, repeated rows go |
| `gold` | `dim_policy` with full history, `fct_premium`, `fct_claim`, `fct_claim_movement`, the forecast and the claim flags |
| `ops` | What was loaded, what was rejected and why, and how long every step took |
| `report` | The views Power BI reads |

Four parts worth a look:

- **Policy history (a type 2 slowly changing dimension).** When cover changes, the old version is kept with its dates.
  Each claim is joined to the cover the customer had **on the day of the loss**, not today's.
- **The forecast never peeks.** Every month end is stored as it looked at that time, using only earlier data. That makes
  the test above fair. It combines two standard insurance methods, chain ladder and Cape Cod.
- **A bounced debit order can arrive weeks later.** 7,917 payments were first reported as paid and later corrected.
  `MERGE` updates them in place.
- **A bad month stops the load.** `ops.check_month` compares the row counts and totals, and throws an error if they
  don't add up. Running a month twice changes nothing, and the tests prove it.

## The Power BI report

[`powerbi/InsuranceClaims.pbip`](powerbi/) has three pages, reads straight from SQL Server, and filters when you click a
bar. The pictures are drawn by DAX measures, with no custom visuals.

![Power BI: who leaves](docs/report-page-2.png)
![Power BI: second look](docs/report-page-3.png)

To open it, run the pipeline first, then press **Refresh now**. Power BI asks how to sign in: use your current Windows
login. It also asks about encryption: LocalDB on your own PC doesn't use it, so press OK.

## Limits

- I wrote the data generator, so the patterns are cleaner than in real life. To make it less easy, about a fifth of the
  dishonest claims are padded bills that no rule here can see.
- A flag means "look again", not "guilty": 44 in 100 flagged claims were honest. A person has to decide.
- The forecast can't see a sudden event coming, such as a hailstorm in the newest month.
- A bounced first debit order goes with leaving. This data can't show that a phone call would make the customer stay.

## Run it

Tested with Python 3.13 on Windows. It needs SQL Server 2022 Express LocalDB (free), with an instance called `insurance`:

```
sqllocaldb create insurance -s
python -m venv .venv
.venv\Scripts\activate
pip install -r requirements.txt
python run.py
```

To use another SQL Server, set `SQLSERVER` to its connection string.

# Query results

Made by `analysis/run_analysis.py` from `questions.sql`. Synthetic data.

## Q1. Is the newest quarter really the best one? Claims cost per R100 of premium, by quarter

| quarter | premium_million | shown_today | likely_in_the_end |
|---|---|---|---|
| 2025-Q1 | 24 | 54.2 | 54.2 |
| 2025-Q2 | 27 | 72.5 | 72.5 |
| 2025-Q3 | 30 | 54.7 | 54.7 |
| 2025-Q4 | 33 | 64.2 | 64.2 |
| 2026-Q1 | 35 | 62.8 | 62.8 |
| 2026-Q2 | 39 | 53.2 | 53.7 |
| 2026-Q3 | 42 | 59.0 | 63.4 |
| 2026-Q4 | 29 | 43.2 | 63.0 |

## Q2. Can that estimate be trusted? Old estimates of the newest three months, against what those months cost by now

| method | month_ends | average_miss | worst_miss |
|---|---|---|---|
| Claims reported so far | 15 | 15.7 | 19.2 |
| With the estimate | 15 | 2.1 | 4.6 |

## Q3. Which products cost the most in claims, per R100 of premium?

| product | premium_million | claims_per_r100 |
|---|---|---|
| Household | 39 | 70.9 |
| Car | 172 | 63.1 |
| Phone | 13 | 58.2 |
| Funeral | 36 | 42.0 |

## Q4. Does the very first debit order tell us who will stop paying? Policies sold February 2025 to May 2026, lapsed within 6 months

| start | policies | lapsed_in_6_months | percent_lapsed |
|---|---|---|---|
| First debit order bounced | 700 | 291 | 41.6 |
| First debit order paid | 12,100 | 480 | 4.0 |

## Q5. Who sells policies that don't last? Sold February to November 2025, lapsed within a year (sellers with 50 or more sales, worst five)

| seller | sold | percent_lapsed |
|---|---|---|
| Broker B07 | 369 | 28.2 |
| Broker B15 | 136 | 27.9 |
| Call centre | 2,201 | 16.5 |
| Broker B20 | 64 | 12.5 |
| Broker B03 | 66 | 12.1 |

## Q6. The same, for all sellers in a channel

| seller | sold | percent_lapsed |
|---|---|---|
| Brokers B07 and B15 | 505 | 28.1 |
| Call centre | 2,201 | 16.5 |
| Online | 1,772 | 9.7 |
| The other 22 brokers | 2,471 | 7.4 |
| Bank partner | 1,051 | 1.0 |

## Q7. Which warning signs are worth a second look?

| rule_name | flagged | really_dishonest | percent_right |
|---|---|---|---|
| Cover raised in the 30 days before | 110 | 80 | 72.7 |
| Bank account shared by 3+ customers | 104 | 62 | 59.6 |
| Policy less than 30 days old | 263 | 123 | 46.8 |
| Any claim at all | 4,293 | 335 | 7.8 |
| Third claim in 12 months | 68 | 2 | 2.9 |

## Q8. If we check only claims with one of the three good signs, how much do we catch?

| claims_investigated | claims_flagged | percent_flagged | percent_of_dishonest_caught | percent_of_flags_right |
|---|---|---|---|---|
| 4,293 | 471 | 11.0 | 78.8 | 56.1 |

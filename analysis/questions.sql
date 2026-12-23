-- Q1. Is the newest quarter really the best one? Claims cost per R100 of premium, by quarter
select concat(year(loss_month), '-Q', datepart(quarter, loss_month)) as quarter, convert(int, sum(premium) / 1000000) as premium_million,
       convert(decimal(5, 1), 100 * sum(cost_so_far) / sum(premium)) as shown_today, convert(decimal(5, 1), 100 * sum(estimated_cost) / sum(premium)) as likely_in_the_end
from gold.claim_estimate where as_at_month = (select max(as_at_month) from gold.claim_estimate)
group by year(loss_month), datepart(quarter, loss_month) order by 1;

-- Q2. Can that estimate be trusted? Old estimates of the newest three months, against what those months cost by now
with m as (select as_at_month, 100 * sum(cost_shown) / sum(premium) as shown, 100 * sum(cost_estimated) / sum(premium) as estimated, 100 * sum(cost_now) / sum(premium_now) as turned_out
           from gold.v_estimate_marked where as_at_month between '2025-06-01' and '2026-08-01' group by as_at_month)
select 'Claims reported so far' as method, count(*) as month_ends, convert(decimal(5, 1), avg(abs(shown - turned_out))) as average_miss, convert(decimal(5, 1), max(abs(shown - turned_out))) as worst_miss from m
union all select 'With the estimate', count(*), convert(decimal(5, 1), avg(abs(estimated - turned_out))), convert(decimal(5, 1), max(abs(estimated - turned_out))) from m;

-- Q3. Which products cost the most in claims, per R100 of premium?
select product, convert(int, sum(premium) / 1000000) as premium_million, convert(decimal(5, 1), 100 * sum(estimated_cost) / sum(premium)) as claims_per_r100
from gold.claim_estimate e join gold.dim_product p on p.product_key = e.product_key where as_at_month = (select max(as_at_month) from gold.claim_estimate)
group by product order by 3 desc;

-- Q4. Does the very first debit order tell us who will stop paying? Policies sold February 2025 to May 2026, lapsed within 6 months
select iif(first_debit_bounced = 1, 'First debit order bounced', 'First debit order paid') as start, count(*) as policies,
       sum(iif(status = 'LAPSED' and months_kept <= 6, 1, 0)) as lapsed_in_6_months, convert(decimal(5, 1), avg(iif(status = 'LAPSED' and months_kept <= 6, 100.0, 0))) as percent_lapsed
from gold.v_policy where start_date between '2025-02-01' and '2026-05-01' group by first_debit_bounced order by 1;

-- Q5. Who sells policies that don't last? Sold February to November 2025, lapsed within a year (sellers with 50 or more sales, worst five)
select top 5 iif(broker_code = '-', channel, concat('Broker ', broker_code)) as seller, count(*) as sold, convert(decimal(5, 1), avg(iif(status = 'LAPSED' and months_kept <= 12, 100.0, 0))) as percent_lapsed
from gold.v_policy where start_date between '2025-02-01' and '2025-11-01' group by channel, broker_code having count(*) >= 50 order by 3 desc;

-- Q6. The same, for all sellers in a channel
select iif(broker_code in ('B07', 'B15'), 'Brokers B07 and B15', iif(channel = 'Broker', 'The other 22 brokers', channel)) as seller, count(*) as sold,
       convert(decimal(5, 1), avg(iif(status = 'LAPSED' and months_kept <= 12, 100.0, 0))) as percent_lapsed
from gold.v_policy where start_date between '2025-02-01' and '2025-11-01'
group by iif(broker_code in ('B07', 'B15'), 'Brokers B07 and B15', iif(channel = 'Broker', 'The other 22 brokers', channel)) order by 3 desc;

-- Q7. Which warning signs are worth a second look?
select rule_name, flagged, really_dishonest, convert(decimal(5, 1), 100 * hit_rate) as percent_right from gold.v_rule
union all select 'Any claim at all', count(*), sum(iif(result = 'DISHONEST', 1, 0)), convert(decimal(5, 1), avg(iif(result = 'DISHONEST', 100.0, 0))) from silver.investigations
order by 4 desc;

-- Q8. If we check only claims with one of the three good signs, how much do we catch?
select count(*) as claims_investigated, sum(iif(flags is not null, 1, 0)) as claims_flagged, convert(decimal(5, 1), 100.0 * sum(iif(flags is not null, 1, 0)) / count(*)) as percent_flagged,
       convert(decimal(5, 1), 100.0 * sum(iif(flags is not null and investigation = 'DISHONEST', 1, 0)) / sum(iif(investigation = 'DISHONEST', 1, 0))) as percent_of_dishonest_caught,
       convert(decimal(5, 1), 100.0 * sum(iif(flags is not null and investigation = 'DISHONEST', 1, 0)) / sum(iif(flags is not null, 1, 0))) as percent_of_flags_right
from gold.v_claim where investigation is not null;

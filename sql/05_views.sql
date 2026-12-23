-- What the report and the analysis read. "Cost ratio" = what claims cost for every rand of premium (insurers call it the loss ratio).

create or alter view gold.v_policy as   -- one row per policy: how it started and how it ended
select c.policy_no, c.customer_id, pr.product, s.channel, s.broker_code, c.province, c.start_date, c.status, iif(c.status = 'ACTIVE', null, c.valid_from) as end_date,
       datediff(month, c.start_date, c.valid_from) as months_kept, f.is_bounced as first_debit_bounced
from gold.dim_policy c
join gold.dim_product pr on pr.product_key = c.product_key
join gold.dim_seller s on s.seller_key = c.seller_key
outer apply (select top 1 p.is_bounced from gold.dim_policy v join gold.fct_premium p on p.policy_key = v.policy_key
             where v.policy_no = c.policy_no and p.due_date_key = convert(int, convert(char(8), c.start_date, 112))) f
where c.is_current = 1;
go

create or alter view gold.v_claim as   -- one row per claim, with the cover as it was on the day of the loss
select f.claim_no, p.policy_no, p.customer_id, pr.product, s.channel, s.broker_code, p.province, l.full_date as loss_date, l.month_start as loss_month, r.full_date as reported_date,
       f.days_to_report, f.cause, p.cover_amount, f.paid, f.still_open, f.cost, f.status, i.result as investigation,
       (select string_agg(g.rule_name, ' + ') within group (order by g.rule_name) from gold.claim_flag g where g.claim_no = f.claim_no and g.rule_name <> 'Third claim in 12 months') as flags
from gold.fct_claim f
join gold.dim_policy p on p.policy_key = f.policy_key
join gold.dim_product pr on pr.product_key = p.product_key
join gold.dim_seller s on s.seller_key = p.seller_key
join gold.dim_date l on l.date_key = f.loss_date_key
join gold.dim_date r on r.date_key = f.reported_date_key
left join silver.investigations i on i.claim_no = f.claim_no;
go

create or alter view gold.v_estimate_marked as   -- the newest three months, as they looked at each month end, next to what we know now
select e.as_at_month, pr.product, sum(e.premium) as premium, sum(e.cost_so_far) as cost_shown, sum(e.estimated_cost) as cost_estimated, sum(n.cost_so_far) as cost_now, sum(n.premium) as premium_now,
       min(n.months_old) as months_since
from gold.claim_estimate e
join gold.dim_product pr on pr.product_key = e.product_key
join gold.claim_estimate n on n.product_key = e.product_key and n.loss_month = e.loss_month and n.as_at_month = (select max(as_at_month) from gold.claim_estimate)
where e.months_old <= 2
group by e.as_at_month, pr.product;
go

create or alter view gold.v_rule as   -- how good is each rule, on claims whose investigation is finished
select g.rule_name, count(*) as flagged, sum(iif(i.result = 'DISHONEST', 1, 0)) as really_dishonest, avg(iif(i.result = 'DISHONEST', 1.0, 0)) as hit_rate, sum(iif(i.result = 'DISHONEST', c.cost, 0)) as rand_dishonest
from gold.claim_flag g join silver.investigations i on i.claim_no = g.claim_no join gold.fct_claim c on c.claim_no = g.claim_no
group by g.rule_name;
go

-- The report schema: what Power BI imports, one view per table in the model.
if schema_id('report') is null exec('create schema report');
go

create or alter view report.products as select product from gold.dim_product;
go

create or alter view report.claim_costs as   -- the newest view of every loss month
select e.loss_month, pr.product, e.premium, e.cost_so_far, e.estimated_cost, e.months_old
from gold.claim_estimate e join gold.dim_product pr on pr.product_key = e.product_key
where e.as_at_month = (select max(as_at_month) from gold.claim_estimate);
go

create or alter view report.forecast_test as   -- old forecasts that are at least three months old, next to what happened. The first five months are left out: too little history
select as_at_month, product, premium, cost_shown, cost_estimated, cost_now, premium_now
from gold.v_estimate_marked
where as_at_month >= (select dateadd(month, 5, min(as_at_month)) from gold.claim_estimate) and as_at_month <= (select dateadd(month, -3, max(as_at_month)) from gold.claim_estimate);
go

create or alter view report.policies as   -- policies sold since February 2025. "watched" = sold long enough ago to judge
select p.policy_no, p.product, iif(p.broker_code = '-', '', p.broker_code) as broker,
       case when p.broker_code in ('B07', 'B15') then 'Brokers B07, B15' when p.channel = 'Broker' then 'Other brokers' else p.channel end as seller,
       p.start_date as start_month, iif(p.first_debit_bounced = 1, 'Bounced', 'Paid') as first_debit,
       iif(p.start_date <= dateadd(month, -6, m.newest), 1, 0) as watched_6, iif(p.start_date <= dateadd(month, -6, m.newest) and p.status = 'LAPSED' and p.months_kept <= 6, 1, 0) as lapsed_6,
       iif(p.start_date <= dateadd(month, -12, m.newest), 1, 0) as watched_12, iif(p.start_date <= dateadd(month, -12, m.newest) and p.status = 'LAPSED' and p.months_kept <= 12, 1, 0) as lapsed_12
from gold.v_policy p cross join (select max(as_at_month) as newest, min(as_at_month) as oldest from gold.claim_estimate) m
where p.start_date > m.oldest;
go

create or alter view report.claims as
select claim_no, product, province, loss_date, reported_date, cost, flags as warning_signs, iif(flags is null, 0, 1) as is_flagged,
       iif(investigation is null, 0, 1) as is_investigated, iif(investigation = 'DISHONEST', 1, 0) as is_dishonest
from gold.v_claim;
go

create or alter view report.warnings as select claim_no, rule_name as warning_sign from gold.claim_flag;
go

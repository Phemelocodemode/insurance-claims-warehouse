-- Silver -> gold, one month at a time.

create or alter procedure gold.load_dimensions @file_month char(7) as
begin
    set nocount on; set xact_abort on;
    begin transaction;
    if not exists (select 1 from gold.dim_date)
        insert gold.dim_date
        select year(d) * 10000 + month(d) * 100 + day(d), d, datefromparts(year(d), month(d), 1), convert(char(7), d, 126), year(d), month(d), concat(year(d), '-Q', datepart(quarter, d))
        from (select dateadd(day, value, convert(date, '2025-01-01')) as d from generate_series(0, 1094)) x;

    select * into #new from silver.policy_changes s
        where s.policy_no in (select silver.to_policy_no(policy_no) from bronze.policy_changes where file_month = @file_month);
    insert gold.dim_product (product) select distinct product from #new where product not in (select product from gold.dim_product) order by product;
    insert gold.dim_seller (channel, broker_code) select distinct channel, isnull(broker_code, '-') from #new n
        where not exists (select 1 from gold.dim_seller s where s.channel = n.channel and s.broker_code = isnull(n.broker_code, '-'));

    -- type 2 history, step 1: the open version of every policy that changed is no longer the current one
    update p set is_current = 0 from gold.dim_policy p
        where p.is_current = 1 and exists (select 1 from #new n where n.policy_no = p.policy_no and n.effective_date > p.valid_from);
    -- step 2: add the new versions
    insert gold.dim_policy (policy_no, customer_id, product_key, seller_key, province, start_date, status, change_reason, monthly_premium, cover_amount, valid_from, valid_to, is_current)
        select n.policy_no, n.customer_id, d.product_key, s.seller_key, n.province, n.start_date, n.status, n.change_reason, n.monthly_premium, n.cover_amount, n.effective_date, '9999-12-31', 0
        from #new n join gold.dim_product d on d.product = n.product join gold.dim_seller s on s.channel = n.channel and s.broker_code = isnull(n.broker_code, '-')
        where not exists (select 1 from gold.dim_policy p where p.policy_no = n.policy_no and p.valid_from = n.effective_date);
    declare @added int = @@rowcount;
    -- step 3: each version ends the day before the next one starts
    with v as (select *, lead(valid_from) over (partition by policy_no order by valid_from) as next_from from gold.dim_policy where policy_no in (select policy_no from #new))
    update v set valid_to = isnull(dateadd(day, -1, next_from), '9999-12-31'), is_current = iif(next_from is null, 1, 0)
        where valid_to <> isnull(dateadd(day, -1, next_from), '9999-12-31') or is_current <> iif(next_from is null, 1, 0);
    commit;
    return @added;
end;
go

create or alter procedure gold.load_facts @file_month char(7) as
begin
    set nocount on; set xact_abort on;
    begin transaction;
    -- premiums: new debit orders, and old ones that turned out to have bounced
    merge gold.fct_premium with (holdlock) as f
    using (select s.debit_id, p.policy_key, year(s.due_date) * 10000 + month(s.due_date) * 100 + day(s.due_date) as due_date_key, s.amount,
                  iif(s.status = 'PAID', s.amount, 0) as paid, iif(s.status = 'PAID', 0, 1) as bounced, s.return_reason
           from silver.debit_orders s join gold.dim_policy p on p.policy_no = s.policy_no and s.due_date between p.valid_from and p.valid_to
           where s.last_file = @file_month) as n on n.debit_id = f.debit_id
    when matched and f.is_bounced <> n.bounced then update set amount_paid = n.paid, is_bounced = n.bounced, return_reason = n.return_reason
    when not matched then insert values (n.debit_id, n.policy_key, n.due_date_key, n.amount, n.paid, n.bounced, n.return_reason);

    -- claims: joined to the version of the policy that was in force on the day of the loss
    insert gold.fct_claim (claim_no, policy_key, loss_date_key, reported_date_key, days_to_report, cause, pay_to_account)
        select c.claim_no, p.policy_key, l.date_key, r.date_key, datediff(day, c.loss_date, c.reported_date), c.cause, c.pay_to_account
        from silver.claims c join gold.dim_policy p on p.policy_no = c.policy_no and c.loss_date between p.valid_from and p.valid_to
        join gold.dim_date l on l.full_date = c.loss_date join gold.dim_date r on r.full_date = c.reported_date
        where c.file_month = @file_month and not exists (select 1 from gold.fct_claim f where f.claim_no = c.claim_no);

    insert gold.fct_claim_movement (movement_id, claim_no, movement_date_key, paid, estimate_change)
        select m.movement_id, m.claim_no, d.date_key, iif(m.movement_type = 'PAYMENT', m.amount, 0), iif(m.movement_type = 'ESTIMATE', m.amount, 0)
        from silver.claim_movements m join gold.dim_date d on d.full_date = m.movement_date
        where m.file_month = @file_month and not exists (select 1 from gold.fct_claim_movement f where f.movement_id = m.movement_id);
    declare @moved int = @@rowcount;

    update f set paid = t.paid, still_open = t.still_open, status = case when t.still_open <> 0 then 'OPEN' when t.paid > 0 then 'PAID' else 'REJECTED' end
        from gold.fct_claim f join (select claim_no, sum(paid) as paid, sum(estimate_change) as still_open from gold.fct_claim_movement
                                    where claim_no in (select claim_no from silver.claim_movements where file_month = @file_month) group by claim_no) t on t.claim_no = f.claim_no;
    commit;
    return @moved;
end;
go

-- What will each month's claims really cost? Late claims and rising repair bills make recent months look better than they are.
-- 1. From older months, learn what share of the final cost is usually known after 0, 1, 2... months (chain ladder).
-- 2. Assume the part we can't see yet costs what this product normally costs for that premium (Cape Cod method).
create or alter procedure gold.estimate_claims @file_month char(7) as
begin
    set nocount on; set xact_abort on;
    declare @now date = convert(date, @file_month + '-01');

    select pr.product_key, d.month_start as loss_month, sum(f.amount_paid) as premium, datediff(month, d.month_start, @now) as months_old
    into #premium from gold.fct_premium f join gold.dim_policy pr on pr.policy_key = f.policy_key join gold.dim_date d on d.date_key = f.due_date_key
    where d.month_start <= @now group by pr.product_key, d.month_start;

    -- the triangle: total cost of each loss month, as it stood after 0, 1, 2... months
    select p.product_key, p.loss_month, g.value as age, isnull(sum(sum(m.cost_change)) over (partition by p.product_key, p.loss_month order by g.value), 0) as cost
    into #triangle
    from #premium p cross apply generate_series(0, p.months_old) g
    left join (select pr.product_key, l.month_start as loss_month, datediff(month, l.month_start, w.month_start) as age, sum(m.cost_change) as cost_change
               from gold.fct_claim_movement m join gold.fct_claim c on c.claim_no = m.claim_no join gold.dim_policy pr on pr.policy_key = c.policy_key
               join gold.dim_date l on l.date_key = c.loss_date_key join gold.dim_date w on w.date_key = m.movement_date_key
               group by pr.product_key, l.month_start, datediff(month, l.month_start, w.month_start)) m
      on m.product_key = p.product_key and m.loss_month = p.loss_month and m.age = g.value
    group by p.product_key, p.loss_month, g.value;

    -- how much the cost grows from one month to the next, then how much is known at each age
    with step as (select a.product_key, a.age, isnull(sum(b.cost) / nullif(sum(a.cost), 0), 1) as growth
                  from #triangle a join #triangle b on b.product_key = a.product_key and b.loss_month = a.loss_month and b.age = a.age + 1 group by a.product_key, a.age),
    known as (select x.product_key, x.age, exp(-isnull(sum(log(s.growth)), 0)) as share_known
              from (select distinct product_key, age from #triangle) x left join step s on s.product_key = x.product_key and s.age >= x.age and s.growth > 0 group by x.product_key, x.age),
    latest as (select p.*, t.cost, k.share_known from #premium p join #triangle t on t.product_key = p.product_key and t.loss_month = p.loss_month and t.age = p.months_old
               join known k on k.product_key = p.product_key and k.age = p.months_old),
    normal as (select product_key, sum(cost) / sum(premium * share_known) as cost_per_rand from latest group by product_key)
    select l.*, l.cost + l.premium * n.cost_per_rand * (1 - l.share_known) as estimated_cost into #answer from latest l join normal n on n.product_key = l.product_key;

    begin transaction;
    delete from gold.claim_estimate where as_at_month = @now;
    insert gold.claim_estimate select @now, product_key, loss_month, months_old, premium, cost, share_known, estimated_cost from #answer;
    declare @n int = @@rowcount;
    commit;
    return @n;
end;
go

-- Four simple rules for claims worth a second look. A flag never rejects a claim, it only puts it in front of a person.
create or alter procedure gold.flag_claims @file_month char(7) as
begin
    set nocount on; set xact_abort on;
    with c as (select f.claim_no, f.pay_to_account, l.full_date as loss_date, p.policy_no, p.customer_id, p.start_date
               from gold.fct_claim f join gold.dim_policy p on p.policy_key = f.policy_key join gold.dim_date l on l.date_key = f.loss_date_key),
    hits as (
        select claim_no, 'Policy less than 30 days old' as rule_name from c where datediff(day, start_date, loss_date) < 30
        union all
        select c.claim_no, 'Cover raised in the 30 days before' from c where exists (select 1 from gold.dim_policy v where v.policy_no = c.policy_no and v.change_reason = 'Cover raised'
                and v.valid_from between dateadd(day, -30, c.loss_date) and c.loss_date)
        union all
        select claim_no, 'Bank account shared by 3+ customers' from c where pay_to_account in (select pay_to_account from c group by pay_to_account having count(distinct customer_id) >= 3)
        union all
        select a.claim_no, 'Third claim in 12 months' from c a join c b on b.customer_id = a.customer_id and b.loss_date between dateadd(year, -1, a.loss_date) and a.loss_date
        group by a.claim_no having count(*) >= 3)
    insert gold.claim_flag select claim_no, rule_name, @file_month from hits h where not exists (select 1 from gold.claim_flag f where f.claim_no = h.claim_no and f.rule_name = h.rule_name);
    return @@rowcount;
end;
go

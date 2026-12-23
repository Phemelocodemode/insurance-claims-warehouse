-- The checks. If one fails, the month fails and the message says which.
create or alter procedure ops.check_month @file_month char(7) as
begin
    set nocount on;
    declare @bad table (problem varchar(200));
    insert @bad select concat('rows not explained in ', feed, ': ', repeated) from ops.load_audit where file_month = @file_month and (repeated < 0 or (feed <> 'claim_movements' and repeated > 0));
    insert @bad select concat('policies with gaps or overlaps in their history: ', count(*)) from (
        select policy_no, valid_to, lead(valid_from) over (partition by policy_no order by valid_from) as next_from from gold.dim_policy) v
        where next_from is not null and datediff(day, valid_to, next_from) <> 1 having count(*) > 0;
    insert @bad select concat('policies without exactly one current version: ', count(*)) from (select policy_no from gold.dim_policy group by policy_no having sum(convert(int, is_current)) <> 1) v having count(*) > 0;
    insert @bad select 'debit orders missing from gold' where (select count(*) from silver.debit_orders) <> (select count(*) from gold.fct_premium);
    insert @bad select 'claims missing from gold' where (select count(*) from silver.claims) <> (select count(*) from gold.fct_claim);
    insert @bad select 'claim totals do not add up to their movements' where (select sum(cost) from gold.fct_claim) <> (select sum(amount) from silver.claim_movements);
    insert @bad select concat('claims paid more than the cover: ', count(*)) from gold.fct_claim c join gold.dim_policy p on p.policy_key = c.policy_key where c.paid > p.cover_amount having count(*) > 0;
    if exists (select 1 from @bad)
    begin
        declare @text nvarchar(2000) = (select string_agg(problem, '; ') from @bad);
        throw 50001, @text, 1;
    end
end;
go

-- One month, start to finish. Every step is logged; if one fails, the reason is logged and the run stops.
create or alter procedure ops.run_month @file_month char(7) as
begin
    set nocount on;
    declare @steps table (n int identity, step varchar(60));
    insert @steps values ('silver.load_policy_changes'), ('silver.load_debit_orders'), ('silver.load_claims'), ('silver.load_claim_movements'), ('silver.load_investigations'),
        ('gold.load_dimensions'), ('gold.load_facts'), ('gold.estimate_claims'), ('gold.flag_claims'), ('ops.check_month');
    declare @n int = 1, @step varchar(60), @rows int, @id int;
    while @n <= (select max(n) from @steps)
    begin
        select @step = step from @steps where n = @n;
        insert ops.run_log (step, file_month, started) values (@step, @file_month, sysdatetime());
        set @id = scope_identity();
        begin try
            exec @rows = @step @file_month;
            update ops.run_log set finished = sysdatetime(), rows_changed = @rows where run_id = @id;
        end try
        begin catch
            if @@trancount > 0 rollback;
            update ops.run_log set finished = sysdatetime(), error_text = error_message() where run_id = @id;
            throw;
        end catch
        set @n += 1;
    end
end;
go

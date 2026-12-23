-- Bronze -> silver. Each procedure handles one month's file and can be run again safely.

-- "R1 234,50", "1234,50" and "1234.50" all become 1234.50. Anything else becomes null.
create or alter function silver.to_rand (@text nvarchar(50)) returns decimal(12, 2) as
begin
    return try_convert(decimal(12, 2), replace(replace(replace(replace(@text, 'R', ''), ' ', ''), nchar(160), ''), ',', '.'));
end;
go
-- "p-0001234" and " P0001234" become P0001234.
create or alter function silver.to_policy_no (@text nvarchar(50)) returns char(8) as
begin
    return upper(replace(trim(@text), '-', ''));
end;
go

create or alter procedure silver.load_policy_changes @file_month char(7) as
begin
    set nocount on; set xact_abort on;
    select silver.to_policy_no(policy_no) as policy_no, try_convert(date, effective_date, 23) as effective_date, customer_id,
           case when product in ('Car', 'Motor') then 'Car' when product in ('Household', 'House contents') then 'Household'
                when product in ('Funeral', 'Funeral plan') then 'Funeral' when product in ('Phone', 'Cellphone') then 'Phone' end as product,
           channel, nullif(broker_code, '') as broker_code, province, try_convert(date, start_date, 23) as start_date, status, change_reason,
           silver.to_rand(monthly_premium) as monthly_premium, silver.to_rand(cover_amount) as cover_amount,
           row_number() over (partition by silver.to_policy_no(policy_no), effective_date order by (select null)) as copy_no
    into #new from bronze.policy_changes where file_month = @file_month;

    begin transaction;
    delete from ops.rejected_rows where feed = 'policy_changes' and file_month = @file_month;
    insert ops.rejected_rows select 'policy_changes', @file_month, policy_no, 'unreadable date, product or amount' from #new
        where effective_date is null or start_date is null or product is null or monthly_premium is null or cover_amount is null;
    declare @bad int = @@rowcount;
    insert silver.policy_changes (policy_no, effective_date, customer_id, product, channel, broker_code, province, start_date, status, change_reason, monthly_premium, cover_amount)
        select policy_no, effective_date, customer_id, product, channel, broker_code, province, start_date, status, change_reason, monthly_premium, cover_amount
        from #new n where copy_no = 1 and effective_date is not null and start_date is not null and product is not null and monthly_premium is not null and cover_amount is not null
          and not exists (select 1 from silver.policy_changes s where s.policy_no = n.policy_no and s.effective_date = n.effective_date);
    exec ops.save_audit 'policy_changes', @file_month, @@rowcount, 0, @bad;
    commit;
end;
go

create or alter procedure silver.load_debit_orders @file_month char(7) as
begin
    set nocount on; set xact_abort on;
    select debit_id, silver.to_policy_no(policy_no) as policy_no, try_convert(date, due_date, 23) as due_date, silver.to_rand(amount) as amount, status,
           nullif(return_reason, '') as return_reason
    into #new from bronze.debit_orders where file_month = @file_month;

    begin transaction;
    delete from ops.rejected_rows where feed = 'debit_orders' and file_month = @file_month;
    insert ops.rejected_rows select 'debit_orders', @file_month, debit_id, 'unreadable date or amount' from #new where due_date is null or amount is null;
    declare @bad int = @@rowcount;
    delete from #new where due_date is null or amount is null;

    -- a debit order that comes back is news about an old one (it bounced after all), so it updates the row
    declare @done table (what nvarchar(10));
    merge silver.debit_orders with (holdlock) as old
    using #new as new on old.debit_id = new.debit_id
    when matched and new.status <> old.status and @file_month > old.last_file then
        update set status = new.status, return_reason = new.return_reason, last_file = @file_month
    when not matched then
        insert (debit_id, policy_no, due_date, amount, status, return_reason, last_file)
        values (new.debit_id, new.policy_no, new.due_date, new.amount, new.status, new.return_reason, @file_month)
    output $action into @done;
    declare @ins int = (select count(*) from @done where what = 'INSERT'), @upd int = (select count(*) from @done where what = 'UPDATE');
    exec ops.save_audit 'debit_orders', @file_month, @ins, @upd, @bad;
    commit;
end;
go

create or alter procedure silver.load_claims @file_month char(7) as
begin
    set nocount on; set xact_abort on;
    select claim_no, silver.to_policy_no(policy_no) as policy_no, try_convert(date, loss_date, 103) as loss_date, try_convert(date, reported_date, 103) as reported_date, cause, pay_to_account
    into #new from bronze.claims where file_month = @file_month;

    begin transaction;
    delete from ops.rejected_rows where feed = 'claims' and file_month = @file_month;
    insert ops.rejected_rows
        select 'claims', @file_month, claim_no, case when loss_date is null or reported_date is null then 'unreadable date' else 'policy does not exist' end from #new n
        where loss_date is null or reported_date is null or not exists (select 1 from silver.policy_changes p where p.policy_no = n.policy_no);
    declare @bad int = @@rowcount;
    insert silver.claims select n.*, @file_month from #new n
        where not exists (select 1 from ops.rejected_rows r where r.feed = 'claims' and r.file_month = @file_month and r.row_id = n.claim_no)
          and not exists (select 1 from silver.claims s where s.claim_no = n.claim_no);
    exec ops.save_audit 'claims', @file_month, @@rowcount, 0, @bad;
    commit;
end;
go

create or alter procedure silver.load_claim_movements @file_month char(7) as
begin
    set nocount on; set xact_abort on;
    select movement_id, claim_no, try_convert(date, movement_date, 103) as movement_date, movement_type, silver.to_rand(amount) as amount
    into #new from bronze.claim_movements where file_month = @file_month;

    begin transaction;
    delete from ops.rejected_rows where feed = 'claim_movements' and file_month = @file_month;
    insert ops.rejected_rows select 'claim_movements', @file_month, movement_id, 'unreadable date or amount, or unknown claim' from #new n
        where movement_date is null or amount is null or not exists (select 1 from silver.claims c where c.claim_no = n.claim_no);
    declare @bad int = @@rowcount;
    insert silver.claim_movements select n.*, @file_month from #new n
        where not exists (select 1 from ops.rejected_rows r where r.feed = 'claim_movements' and r.file_month = @file_month and r.row_id = n.movement_id)
          and not exists (select 1 from silver.claim_movements s where s.movement_id = n.movement_id);
    exec ops.save_audit 'claim_movements', @file_month, @@rowcount, 0, @bad;
    commit;
end;
go

create or alter procedure silver.load_investigations @file_month char(7) as
begin
    set nocount on; set xact_abort on;
    begin transaction;
    insert silver.investigations select claim_no, result, convert(date, closed_date, 103) from bronze.investigations n
        where file_month = @file_month and not exists (select 1 from silver.investigations s where s.claim_no = n.claim_no);
    exec ops.save_audit 'investigations', @file_month, @@rowcount, 0, 0;
    commit;
end;
go

-- Every row received must be explained: new, an update, seen before, or rejected. The first run of a file is the one that counts.
create or alter procedure ops.save_audit @feed varchar(30), @file_month char(7), @inserted int, @updated int, @rejected int as
begin
    set nocount on;
    declare @received int = (select row_count from ops.files_loaded where feed = @feed and file_month = @file_month);
    if @received is not null and not exists (select 1 from ops.load_audit where feed = @feed and file_month = @file_month)
        insert ops.load_audit values (@feed, @file_month, @received, @inserted, @updated, @received - @inserted - @updated - @rejected, @rejected);
end;
go

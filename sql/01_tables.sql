-- Four schemas: bronze (as received), silver (clean), gold (star schema), ops (what ran, and what was rejected).
create schema bronze;
go
create schema silver;
go
create schema gold;
go
create schema ops;
go

-- ---------- bronze: every column is text, exactly as the file had it ----------
create table bronze.policy_changes (policy_no nvarchar(50), customer_id nvarchar(50), product nvarchar(50), channel nvarchar(50), broker_code nvarchar(50),
    province nvarchar(50), start_date nvarchar(50), effective_date nvarchar(50), status nvarchar(50), change_reason nvarchar(50),
    monthly_premium nvarchar(50), cover_amount nvarchar(50), file_month char(7) not null, index ix_month clustered (file_month));
create table bronze.debit_orders (debit_id nvarchar(50), policy_no nvarchar(50), due_date nvarchar(50), amount nvarchar(50), status nvarchar(50),
    return_reason nvarchar(50), file_month char(7) not null, index ix_month clustered (file_month));
create table bronze.claims (claim_no nvarchar(50), policy_no nvarchar(50), loss_date nvarchar(50), reported_date nvarchar(50), cause nvarchar(50),
    pay_to_account nvarchar(50), file_month char(7) not null, index ix_month clustered (file_month));
create table bronze.claim_movements (movement_id nvarchar(50), claim_no nvarchar(50), movement_date nvarchar(50), movement_type nvarchar(50),
    amount nvarchar(50), file_month char(7) not null, index ix_month clustered (file_month));
create table bronze.investigations (claim_no nvarchar(50), result nvarchar(50), closed_date nvarchar(50), file_month char(7) not null, index ix_month clustered (file_month));

-- ---------- ops ----------
create table ops.files_loaded (feed varchar(30), file_month char(7), row_count int not null, loaded_at datetime2(0) not null default sysdatetime(), primary key (feed, file_month));
create table ops.load_audit (feed varchar(30), file_month char(7), received int not null, inserted int not null, updated int not null, repeated int not null,
    rejected int not null, primary key (feed, file_month));
create table ops.rejected_rows (feed varchar(30) not null, file_month char(7) not null, row_id nvarchar(50), reason varchar(60) not null, index ix_feed clustered (feed, file_month));
create table ops.run_log (run_id int identity primary key, step varchar(60) not null, file_month char(7), rows_changed int, started datetime2(3) not null,
    finished datetime2(3), error_text nvarchar(2000));

-- ---------- silver ----------
create table silver.policy_changes (policy_no char(8), effective_date date, customer_id char(7) not null, product varchar(20) not null, channel varchar(20) not null,
    broker_code char(3), province varchar(20) not null, start_date date not null, status varchar(10) not null, change_reason varchar(30) not null,
    monthly_premium decimal(12, 2) not null, cover_amount decimal(12, 2) not null, primary key (policy_no, effective_date));
create table silver.debit_orders (debit_id char(9) primary key, policy_no char(8) not null, due_date date not null, amount decimal(12, 2) not null, status varchar(10) not null,
    return_reason varchar(30), last_file char(7) not null);
create table silver.claims (claim_no char(8) primary key, policy_no char(8) not null, loss_date date not null, reported_date date not null, cause varchar(20) not null,
    pay_to_account char(10) not null, file_month char(7) not null);
create table silver.claim_movements (movement_id char(8) primary key, claim_no char(8) not null, movement_date date not null, movement_type varchar(10) not null,
    amount decimal(12, 2) not null, file_month char(7) not null, index ix_claim (claim_no) include (movement_date, movement_type, amount));
create table silver.investigations (claim_no char(8) primary key, result varchar(10) not null, closed_date date not null);

-- ---------- gold: the star schema ----------
create table gold.dim_date (date_key int primary key, full_date date not null unique, month_start date not null, month_label char(7) not null, year_no smallint not null,
    month_no tinyint not null, quarter_label char(7) not null);
create table gold.dim_product (product_key tinyint identity primary key, product varchar(20) not null unique);
create table gold.dim_seller (seller_key smallint identity primary key, channel varchar(20) not null, broker_code char(3) not null default '-', unique (channel, broker_code));

-- One row for every version of a policy (slowly changing dimension, type 2). A claim must see the cover as it was on the day of the loss.
create table gold.dim_policy (policy_key int identity primary key, policy_no char(8) not null, customer_id char(7) not null, product_key tinyint not null references gold.dim_product,
    seller_key smallint not null references gold.dim_seller, province varchar(20) not null, start_date date not null, status varchar(10) not null, change_reason varchar(30) not null,
    monthly_premium decimal(12, 2) not null, cover_amount decimal(12, 2) not null, valid_from date not null, valid_to date not null, is_current bit not null,
    constraint uq_policy_version unique (policy_no, valid_from), constraint ck_policy_dates check (valid_to >= valid_from));
create unique index ux_policy_current on gold.dim_policy (policy_no) where is_current = 1;

create table gold.fct_premium (debit_id char(9) primary key, policy_key int not null references gold.dim_policy, due_date_key int not null references gold.dim_date,
    amount_due decimal(12, 2) not null, amount_paid decimal(12, 2) not null, is_bounced bit not null, return_reason varchar(30),
    index ix_policy (policy_key) include (due_date_key, amount_due, amount_paid, is_bounced));
create table gold.fct_claim (claim_no char(8) primary key, policy_key int not null references gold.dim_policy, loss_date_key int not null references gold.dim_date,
    reported_date_key int not null references gold.dim_date, days_to_report smallint not null, cause varchar(20) not null, pay_to_account char(10) not null,
    paid decimal(12, 2) not null default 0, still_open decimal(12, 2) not null default 0, cost as (paid + still_open) persisted, status varchar(10) not null default 'OPEN',
    index ix_account (pay_to_account));
create table gold.fct_claim_movement (movement_id char(8) primary key, claim_no char(8) not null references gold.fct_claim, movement_date_key int not null references gold.dim_date,
    paid decimal(12, 2) not null, estimate_change decimal(12, 2) not null, cost_change as (paid + estimate_change) persisted, index ix_claim (claim_no));

-- What we believed at the end of each month. Rows are added and never changed, so old estimates can be marked later.
create table gold.claim_estimate (as_at_month date, product_key tinyint references gold.dim_product, loss_month date, months_old tinyint not null, premium decimal(14, 2) not null,
    cost_so_far decimal(14, 2) not null, share_known decimal(9, 6) not null, estimated_cost decimal(14, 2) not null, primary key (as_at_month, product_key, loss_month));
create table gold.claim_flag (claim_no char(8) references gold.fct_claim, rule_name varchar(40), flagged_month char(7) not null, primary key (claim_no, rule_name));
go

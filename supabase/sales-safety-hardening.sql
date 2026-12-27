-- Anaghaa Sri Fashions: sales safety hardening
-- Apply after sales-orders-setup.sql, returns-exchanges-setup.sql and stock-reconciliation-upgrade.sql.
-- Additive safeguards: retains invoice/product history and makes stock status transitions consistent.

-- Product catalogue access: customers may read only published designs;
-- authenticated administrators retain full product-management access.
alter table public.products enable row level security;
drop policy if exists "Public can view active products" on public.products;
drop policy if exists "Admins manage products" on public.products;
drop policy if exists "Admins can insert products" on public.products;
drop policy if exists "Admins can update products" on public.products;
drop policy if exists "Admins can delete products" on public.products;
create policy "Public can view active products"
on public.products for select
to anon, authenticated
using (
  is_active = true
  or ((select auth.jwt()) -> 'app_metadata' ->> 'role') = 'admin'
);
create policy "Admins can insert products"
on public.products for insert
to authenticated
with check (((select auth.jwt()) -> 'app_metadata' ->> 'role') = 'admin');
create policy "Admins can update products"
on public.products for update
to authenticated
using (((select auth.jwt()) -> 'app_metadata' ->> 'role') = 'admin')
with check (((select auth.jwt()) -> 'app_metadata' ->> 'role') = 'admin');
create policy "Admins can delete products"
on public.products for delete
to authenticated
using (((select auth.jwt()) -> 'app_metadata' ->> 'role') = 'admin');
grant select on public.products to anon, authenticated;
grant insert, update, delete on public.products to authenticated;

-- Admin RPCs run as the caller and are protected by admin-only RLS policies.
-- Trigger/event functions are not exposed as RPC endpoints.
alter function public.record_sales_return(uuid,uuid,integer,text,text,numeric,uuid,integer,text) security invoker;
revoke all on function public.record_sales_return(uuid,uuid,integer,text,text,numeric,uuid,integer,text) from public, anon;
grant execute on function public.record_sales_return(uuid,uuid,integer,text,text,numeric,uuid,integer,text) to authenticated;
alter function public.set_product_opening_stock(uuid,integer) security invoker;
revoke all on function public.set_product_opening_stock(uuid,integer) from public, anon;
grant execute on function public.set_product_opening_stock(uuid,integer) to authenticated;
alter function public.adjust_product_stock(uuid,text,integer,text) security invoker;
revoke all on function public.adjust_product_stock(uuid,text,integer,text) from public, anon;
grant execute on function public.adjust_product_stock(uuid,text,integer,text) to authenticated;
revoke all on function public.record_sales_returns_atomic(uuid,text,text,jsonb,uuid,integer,text) from public, anon;
grant execute on function public.record_sales_returns_atomic(uuid,text,text,jsonb,uuid,integer,text) to authenticated;
revoke all on function public.delete_sales_order(uuid) from public, anon, authenticated;
grant select, insert on public.sales_returns to authenticated;
revoke all on function public.refresh_sales_order_totals() from public, anon, authenticated;
revoke all on function public.rls_auto_enable() from public, anon, authenticated;

-- Keep payments within invoice value. NOT VALID preserves migration compatibility
-- with any historical rows; all new/updated rows are enforced immediately.
alter table public.sales_orders
  drop constraint if exists sales_orders_paid_not_over_total;
alter table public.sales_orders
  add constraint sales_orders_paid_not_over_total
  check (amount_paid <= total_amount) not valid;

-- Immutable design codes and retained product records.
create or replace function public.protect_product_identity_and_history()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Product records cannot be deleted. Hide the design instead to preserve its code and history.';
  end if;
  if new.design_code is distinct from old.design_code then
    raise exception 'Design codes are permanent and cannot be changed or reused.';
  end if;
  return new;
end;
$$;

drop trigger if exists protect_product_identity_and_history on public.products;
create trigger protect_product_identity_and_history
before update or delete on public.products
for each row execute function public.protect_product_identity_and_history();

-- Retain invoices once confirmed. Pending draft cleanup remains possible.
create or replace function public.protect_sales_invoice_history()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if old.status in ('confirmed','completed','cancelled') then
    raise exception 'Confirmed invoice history cannot be deleted. Cancel the invoice and retain its audit trail.';
  end if;
  return old;
end;
$$;

drop trigger if exists protect_sales_invoice_history on public.sales_orders;
create trigger protect_sales_invoice_history
before delete on public.sales_orders
for each row execute function public.protect_sales_invoice_history();

-- Stock is deducted on entry into either sellable final state, and restored
-- exactly once when a confirmed/completed invoice is cancelled.
create or replace function public.apply_sales_order_stock()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_item record;
begin
  if old.status is distinct from new.status then
    if old.status = 'cancelled' and new.status <> 'cancelled' then
      raise exception 'A cancelled invoice cannot be reactivated. Create a new invoice instead.';
    end if;
    if old.status in ('confirmed','completed') and new.status = 'pending' then
      raise exception 'A confirmed invoice cannot be changed back to pending.';
    end if;

    if new.status in ('confirmed','completed')
       and old.status not in ('confirmed','completed') then
      for v_item in
        select product_id, sum(quantity)::integer as quantity
        from public.sales_order_items
        where order_id = new.id
        group by product_id
      loop
        update public.products
        set stock_quantity = stock_quantity - v_item.quantity
        where id = v_item.product_id
          and stock_is_set = true
          and stock_quantity >= v_item.quantity;
        if not found then
          raise exception 'Insufficient or uninitialized stock for one or more products. Invoice was not confirmed.';
        end if;
      end loop;
    elsif old.status in ('confirmed','completed')
       and new.status = 'cancelled' then
      -- Reverse the net invoice + return + exchange stock movement.
      for v_item in
        with movements as (
          select product_id, sum(quantity)::integer as sold_qty,
                 0::integer as returned_qty, 0::integer as replacement_qty
          from public.sales_order_items
          where order_id = new.id
          group by product_id
          union all
          select returned_product_id, 0,
                 sum(returned_quantity)::integer, 0
          from public.sales_returns
          where sales_order_id = new.id
          group by returned_product_id
          union all
          select replacement_product_id, 0, 0,
                 sum(replacement_quantity)::integer
          from public.sales_returns
          where sales_order_id = new.id
            and replacement_product_id is not null
          group by replacement_product_id
        )
        select product_id,
               sum(sold_qty - returned_qty + replacement_qty)::integer as quantity
        from movements
        group by product_id
        having sum(sold_qty - returned_qty + replacement_qty) <> 0
      loop
        update public.products
        set stock_quantity = stock_quantity + v_item.quantity
        where id = v_item.product_id
          and stock_is_set = true
          and stock_quantity + v_item.quantity >= 0;
        if not found then
          raise exception 'Stock could not be safely restored while cancelling this invoice.';
        end if;
      end loop;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists sales_order_stock_change on public.sales_orders;
create trigger sales_order_stock_change
before update of status on public.sales_orders
for each row execute function public.apply_sales_order_stock();
revoke all on function public.apply_sales_order_stock() from public, anon, authenticated;

-- Reject overpayments at the database layer, not only in the browser.
create or replace function public.enforce_sales_payment_limit()
returns trigger
language plpgsql
security invoker
set search_path = public
as $$
declare
  invoice_total numeric(12,2);
  already_paid numeric(12,2);
  refunded numeric(12,2);
  invoice_status text;
begin
  select total_amount, status into invoice_total, invoice_status
  from public.sales_orders
  where id = new.order_id
  for update;

  if not found then
    raise exception 'Invoice not found.';
  end if;
  if invoice_status = 'cancelled' then
    raise exception 'Payments cannot be added to a cancelled invoice.';
  end if;

  select coalesce(sum(amount),0) into already_paid
  from public.sales_payments
  where order_id = new.order_id
    and (tg_op = 'INSERT' or id <> new.id);

  select coalesce(sum(refund_amount),0) into refunded
  from public.sales_returns
  where sales_order_id = new.order_id;

  if already_paid + new.amount + refunded > invoice_total then
    raise exception 'Payment exceeds the remaining invoice balance after refunds.';
  end if;
  return new;
end;
$$;

drop trigger if exists enforce_sales_payment_limit on public.sales_payments;
create trigger enforce_sales_payment_limit
before insert or update of order_id, amount on public.sales_payments
for each row execute function public.enforce_sales_payment_limit();
revoke all on function public.enforce_sales_payment_limit() from public, anon, authenticated;

-- Never allow confirmed invoice items to be edited or removed; corrections
-- should be handled through a return/exchange or a new invoice.
create or replace function public.protect_confirmed_invoice_items()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  target_order uuid;
  target_status text;
begin
  target_order := case when tg_op = 'DELETE' then old.order_id else new.order_id end;
  select status into target_status from public.sales_orders where id = target_order;
  if target_status in ('confirmed','completed','cancelled') then
    raise exception 'Items on a confirmed invoice are locked. Use the returns/exchanges workflow for corrections.';
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;

drop trigger if exists protect_confirmed_invoice_items on public.sales_order_items;
create trigger protect_confirmed_invoice_items
before update or delete on public.sales_order_items
for each row execute function public.protect_confirmed_invoice_items();


-- Payment entries are append-only so the receipt audit trail cannot be edited
-- or erased. Record corrections as separate authorised financial adjustments.
create or replace function public.protect_sales_payment_history()
returns trigger
language plpgsql
set search_path = public
as $$
declare
  parent_status text;
begin
  if tg_op = 'DELETE' then
    select status into parent_status
    from public.sales_orders
    where id = old.order_id;
    -- Permit cleanup only while an unconfirmed draft invoice is being removed.
    -- Confirmed/completed/cancelled payment records remain immutable.
    if parent_status = 'pending' then
      return old;
    end if;
  end if;
  raise exception 'Payment history is retained and cannot be edited or deleted.';
end;
$$;

drop trigger if exists protect_sales_payment_history on public.sales_payments;
create trigger protect_sales_payment_history
before update or delete on public.sales_payments
for each row execute function public.protect_sales_payment_history();

-- Track automatic sold-out hiding separately from manual Hide / Show choices.
-- A manual hidden design is never reactivated by a stock update.
alter table public.products
  add column if not exists sold_out_hidden boolean not null default false;

create or replace function public.sync_sold_out_visibility()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  -- Initialize the opening balance for newly-created, stock-tracked products.
  if tg_op = 'INSERT' and coalesce(new.stock_is_set,false)
     and new.opening_stock_quantity is null then
    new.opening_stock_quantity := coalesce(new.stock_quantity,0);
  end if;

  -- A deliberate manual hide takes precedence over automatic sold-out hiding.
  if tg_op = 'UPDATE' and new.is_active is distinct from old.is_active
     and new.is_active = false then
    new.sold_out_hidden := false;
  end if;

  if coalesce(new.stock_is_set,false) and coalesce(new.stock_quantity,0) <= 0 then
    if coalesce(new.is_active,true) then
      new.is_active := false;
      new.sold_out_hidden := true;
    end if;
  elsif coalesce(new.stock_is_set,false) and coalesce(new.stock_quantity,0) > 0
        and coalesce(new.sold_out_hidden,false) then
    new.is_active := true;
    new.sold_out_hidden := false;
  end if;
  return new;
end;
$$;

drop trigger if exists sync_sold_out_visibility on public.products;
create trigger sync_sold_out_visibility
before insert or update of stock_quantity, stock_is_set, is_active on public.products
for each row execute function public.sync_sold_out_visibility();

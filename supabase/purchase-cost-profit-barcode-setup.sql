-- Anaghaa Sri Fashions: purchase cost, profit snapshots and barcode support
-- Additive migration. Apply after sales/order and stock setup migrations.
-- Merchant costs live in a separate admin-only table and are never exposed by
-- the public products catalogue API.

create table if not exists public.product_purchase_costs (
  product_id uuid primary key references public.products(id) on delete restrict,
  purchase_cost numeric(12,2) not null check (purchase_cost >= 0),
  updated_at timestamptz not null default now()
);

alter table public.product_purchase_costs enable row level security;
drop policy if exists "Admins manage product purchase costs" on public.product_purchase_costs;
create policy "Admins manage product purchase costs"
on public.product_purchase_costs
for all to authenticated
using (((select auth.jwt()) -> 'app_metadata' ->> 'role') = 'admin')
with check (((select auth.jwt()) -> 'app_metadata' ->> 'role') = 'admin');

grant select, insert, update on public.product_purchase_costs to authenticated;
revoke all on public.product_purchase_costs from anon;

alter table public.sales_order_items
  add column if not exists unit_purchase_cost numeric(12,2);

alter table public.sales_order_items
  drop constraint if exists sales_order_items_unit_purchase_cost_nonnegative;
alter table public.sales_order_items
  add constraint sales_order_items_unit_purchase_cost_nonnegative
  check (unit_purchase_cost is null or unit_purchase_cost >= 0);

-- Preserve purchase cost at the time of sale. Updating the current merchant
-- cost later must never rewrite historical invoice profitability.
create or replace function public.snapshot_sales_item_purchase_cost()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  current_cost numeric(12,2);
begin
  if new.unit_purchase_cost is null then
    select purchase_cost into current_cost
    from public.product_purchase_costs
    where product_id = new.product_id;
    new.unit_purchase_cost := current_cost;
  end if;
  return new;
end;
$$;

drop trigger if exists snapshot_sales_item_purchase_cost on public.sales_order_items;
create trigger snapshot_sales_item_purchase_cost
before insert on public.sales_order_items
for each row execute function public.snapshot_sales_item_purchase_cost();

revoke all on function public.snapshot_sales_item_purchase_cost() from public, anon, authenticated;

-- The barcode itself uses the permanent design_code. Barcode images are
-- generated client-side for printing; no third-party service receives product data.

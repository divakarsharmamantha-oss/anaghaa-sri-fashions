-- Anaghaa Sri Fashions: purchase cost, profit snapshots and barcode support
-- Additive migration. Apply after sales/order and stock setup migrations.
-- Purchase costs remain private in the admin database; never expose them through public product queries.

alter table public.products
  add column if not exists purchase_cost numeric(12,2);

alter table public.products
  drop constraint if exists products_purchase_cost_nonnegative;
alter table public.products
  add constraint products_purchase_cost_nonnegative
  check (purchase_cost is null or purchase_cost >= 0);

alter table public.sales_order_items
  add column if not exists unit_purchase_cost numeric(12,2);

alter table public.sales_order_items
  drop constraint if exists sales_order_items_unit_purchase_cost_nonnegative;
alter table public.sales_order_items
  add constraint sales_order_items_unit_purchase_cost_nonnegative
  check (unit_purchase_cost is null or unit_purchase_cost >= 0);

-- Preserve purchase cost at the time of sale. Updating a product's current
-- merchant cost later must never rewrite historical invoice profitability.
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
    from public.products
    where id = new.product_id;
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

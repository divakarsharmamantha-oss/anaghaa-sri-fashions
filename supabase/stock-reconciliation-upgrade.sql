-- Anaghaa Sri Fashions: safe stock opening and reconciliation upgrade
-- Additive and rerunnable. Does not delete products, design codes, invoices or history.
-- Apply in Supabase SQL Editor before deploying the matching admin.html update.

alter table public.products
  add column if not exists opening_stock_quantity integer;

alter table public.products
  drop constraint if exists products_opening_stock_quantity_nonnegative;

alter table public.products
  add constraint products_opening_stock_quantity_nonnegative
  check (opening_stock_quantity is null or opening_stock_quantity >= 0);

-- Reconstruct opening stock from the current balance and recorded movements.
-- This keeps any sales, returns, replacement items and stock adjustments made
-- before this migration from being counted twice.
with sold as (
  select i.product_id, sum(i.quantity)::integer as qty
  from public.sales_order_items i
  join public.sales_orders o on o.id = i.order_id
  where o.status in ('confirmed', 'completed')
  group by i.product_id
),
returned as (
  select returned_product_id as product_id, sum(returned_quantity)::integer as qty
  from public.sales_returns
  group by returned_product_id
),
replaced as (
  select replacement_product_id as product_id, sum(replacement_quantity)::integer as qty
  from public.sales_returns
  where replacement_product_id is not null
  group by replacement_product_id
),
adjustments as (
  select product_id,
    sum(quantity) filter (where adjustment_type = 'additional_stock')::integer as added,
    sum(quantity) filter (where adjustment_type = 'damaged')::integer as damaged,
    sum(quantity) filter (where adjustment_type = 'customer_return')::integer as customer_returned
  from public.stock_adjustments
  group by product_id
)
update public.products p
set opening_stock_quantity =
  coalesce(p.stock_quantity, 0)
  - coalesce((select a.added from adjustments a where a.product_id = p.id), 0)
  - coalesce((select r.qty from returned r where r.product_id = p.id), 0)
  - coalesce((select a.customer_returned from adjustments a where a.product_id = p.id), 0)
  + coalesce((select s.qty from sold s where s.product_id = p.id), 0)
  + coalesce((select x.qty from replaced x where x.product_id = p.id), 0)
  + coalesce((select a.damaged from adjustments a where a.product_id = p.id), 0)
where p.stock_is_set = true
  and p.opening_stock_quantity is null;

drop function if exists public.set_product_opening_stock(uuid, integer);
create function public.set_product_opening_stock(
  p_product_id uuid,
  p_quantity integer
)
returns boolean
language plpgsql
security invoker
set search_path = public
as $$
begin
  if coalesce(auth.jwt() -> 'app_metadata' ->> 'role', '') <> 'admin' then
    raise exception 'Administrator access required';
  end if;

  if p_quantity is null or p_quantity < 0 then
    raise exception 'Opening stock must be a whole number of zero or more';
  end if;

  update public.products
  set opening_stock_quantity = p_quantity,
      stock_quantity = p_quantity,
      stock_is_set = true
  where id = p_product_id
    and coalesce(stock_is_set, false) = false;

  if not found then
    raise exception 'Product not found or opening stock has already been recorded. Existing stock was not changed.';
  end if;
  return true;
end;
$$;

revoke all on function public.set_product_opening_stock(uuid, integer) from public, anon;
grant execute on function public.set_product_opening_stock(uuid, integer) to authenticated;

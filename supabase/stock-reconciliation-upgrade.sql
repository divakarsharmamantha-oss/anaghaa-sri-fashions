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

-- Existing tracked products are backfilled only when the opening quantity is absent.
-- At the time of this migration, the audited database has no sales, returns or stock adjustments.
update public.products
set opening_stock_quantity = coalesce(stock_quantity, 0)
where stock_is_set = true
  and opening_stock_quantity is null;

create or replace function public.set_product_opening_stock(
  p_product_id uuid,
  p_quantity integer
)
returns void
language plpgsql
security definer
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
end;
$$;

revoke all on function public.set_product_opening_stock(uuid, integer) from public;
grant execute on function public.set_product_opening_stock(uuid, integer) to authenticated;

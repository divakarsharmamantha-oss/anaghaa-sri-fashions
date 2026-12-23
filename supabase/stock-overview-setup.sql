-- Anaghaa Sri Fashions: opening, sold, returned and available stock overview
-- Run once in Supabase Dashboard > SQL Editor.
alter table public.products
  add column if not exists opening_stock_quantity integer;

-- Preserve the current available quantity as the opening quantity for products
-- whose opening stock was already entered. New entries are saved below.
update public.products
set opening_stock_quantity = coalesce(stock_quantity, 0)
where stock_is_set = true
  and opening_stock_quantity is null;

create or replace function public.set_product_opening_stock(p_product_id uuid, p_quantity integer)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if coalesce(auth.jwt() -> 'app_metadata' ->> 'role','') <> 'admin' then
    raise exception 'Administrator access required';
  end if;
  if p_quantity < 0 then
    raise exception 'Stock cannot be negative';
  end if;

  update public.products
  set opening_stock_quantity = p_quantity,
      stock_quantity = p_quantity,
      stock_is_set = true
  where id = p_product_id;

  if not found then
    raise exception 'Product not found';
  end if;
end;
$$;

grant execute on function public.set_product_opening_stock(uuid, integer) to authenticated;

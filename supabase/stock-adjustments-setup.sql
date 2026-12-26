-- Anaghaa Sri Fashions: stock adjustment history and secure stock updates
-- Run once in Supabase Dashboard > SQL Editor.

create table if not exists public.stock_adjustments (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete restrict,
  design_code text not null,
  adjustment_type text not null
    check (adjustment_type in ('additional_stock','damaged','customer_return')),
  quantity integer not null check (quantity > 0),
  stock_before integer not null check (stock_before >= 0),
  stock_after integer not null check (stock_after >= 0),
  notes text,
  created_at timestamptz not null default now()
);

create index if not exists stock_adjustments_product_date_idx
on public.stock_adjustments(product_id, created_at desc);

create index if not exists stock_adjustments_date_idx
on public.stock_adjustments(created_at desc);

alter table public.stock_adjustments enable row level security;

drop policy if exists "Admin manages stock adjustments" on public.stock_adjustments;
create policy "Admin manages stock adjustments"
on public.stock_adjustments
for all to authenticated
using (((select auth.jwt()) -> 'app_metadata' ->> 'role') = 'admin')
with check (((select auth.jwt()) -> 'app_metadata' ->> 'role') = 'admin');

grant select, insert, update, delete on public.stock_adjustments to authenticated;

create or replace function public.adjust_product_stock(
  p_product_id uuid,
  p_adjustment_type text,
  p_quantity integer,
  p_notes text default null
)
returns table(new_stock integer, adjustment_id uuid)
language plpgsql
security definer
set search_path = public
as $$
declare
  current_stock integer;
  product_code text;
  updated_stock integer;
  saved_id uuid;
begin
  if coalesce(auth.jwt() -> 'app_metadata' ->> 'role','') <> 'admin' then
    raise exception 'Administrator access required';
  end if;

  if p_adjustment_type not in ('additional_stock','damaged','customer_return') then
    raise exception 'Invalid stock adjustment type';
  end if;

  if p_quantity is null or p_quantity <= 0 then
    raise exception 'Quantity must be a whole number greater than zero';
  end if;

  select p.stock_quantity, p.design_code
  into current_stock, product_code
  from public.products p
  where p.id = p_product_id
    and p.stock_is_set = true
  for update;

  if not found then
    raise exception 'Product not found or opening stock has not been entered';
  end if;

  if p_adjustment_type = 'damaged' then
    if current_stock < p_quantity then
      raise exception 'Damaged quantity cannot exceed available stock';
    end if;
    updated_stock := current_stock - p_quantity;
  else
    updated_stock := current_stock + p_quantity;
  end if;

  update public.products
  set stock_quantity = updated_stock
  where id = p_product_id;

  insert into public.stock_adjustments
    (product_id, design_code, adjustment_type, quantity, stock_before, stock_after, notes)
  values
    (p_product_id, product_code, p_adjustment_type, p_quantity, current_stock, updated_stock, nullif(trim(p_notes), ''))
  returning id into saved_id;

  return query select updated_stock, saved_id;
end;
$$;

grant execute on function public.adjust_product_stock(uuid,text,integer,text)
to authenticated;

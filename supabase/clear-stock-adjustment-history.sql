-- Anaghaa Sri Fashions: clear ALL stock adjustment history safely.
-- Run once in Supabase SQL Editor before using the Admin Portal button.
-- This reverses the net stock effect of every adjustment before deleting its history.
-- If reversing would make any product stock negative, the whole operation is cancelled.

create or replace function public.clear_stock_adjustment_history()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_product_id uuid;
  v_current integer;
  v_delta integer;
  v_new integer;
  v_deleted integer := 0;
begin
  if coalesce(auth.jwt() -> 'app_metadata' ->> 'role','') <> 'admin' then
    raise exception 'Administrator access required.';
  end if;

  -- Lock each affected product in a stable order.
  for v_product_id in
    select distinct product_id
    from public.stock_adjustments
    order by product_id
  loop
    select stock_quantity
      into v_current
    from public.products
    where id = v_product_id
    for update;

    if not found then
      raise exception 'A product linked to stock adjustment history no longer exists.';
    end if;

    -- Positive delta means stock was added; damaged items are negative.
    select coalesce(sum(
      case
        when adjustment_type = 'damaged' then -quantity
        else quantity
      end
    ), 0)::integer
    into v_delta
    from public.stock_adjustments
    where product_id = v_product_id;

    v_new := v_current - v_delta;

    if v_new < 0 then
      raise exception
        'Cannot clear adjustment history: reversing adjustments would make product % stock negative. Current stock %, adjustment net %.',
        v_product_id, v_current, v_delta;
    end if;

    update public.products
    set stock_quantity = v_new
    where id = v_product_id;
  end loop;

  delete from public.stock_adjustments;
  get diagnostics v_deleted = row_count;

  return jsonb_build_object(
    'cleared', true,
    'deleted_adjustments', v_deleted
  );
end;
$$;

revoke all on function public.clear_stock_adjustment_history() from public;
grant execute on function public.clear_stock_adjustment_history() to authenticated;

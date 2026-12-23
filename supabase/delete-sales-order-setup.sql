-- Anaghaa Sri Fashions: safely delete an invoice, including its return/exchange records.
-- Run once in Supabase Dashboard > SQL Editor.

create or replace function public.delete_sales_order(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_order public.sales_orders%rowtype;
  v_item record;
  v_return record;
  v_returned integer;
begin
  if coalesce(auth.jwt() -> 'app_metadata' ->> 'role','') <> 'admin' then
    raise exception 'Administrator access required.';
  end if;

  select * into v_order
  from public.sales_orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'Invoice was not found.';
  end if;

  -- For confirmed/completed invoices, restore only the net stock movement.
  -- Returned units are already back in stock; exchanged replacement units
  -- must also be restored before deleting the return history.
  if v_order.status in ('confirmed','completed') then
    for v_item in
      select product_id, sum(quantity)::integer as sold_quantity
      from public.sales_order_items
      where order_id = p_order_id
      group by product_id
    loop
      select coalesce(sum(returned_quantity),0)::integer into v_returned
      from public.sales_returns
      where sales_order_id = p_order_id
        and returned_product_id = v_item.product_id;

      update public.products
      set stock_quantity = stock_quantity + v_item.sold_quantity - v_returned
      where id = v_item.product_id;
    end loop;

    for v_return in
      select replacement_product_id, sum(replacement_quantity)::integer as replacement_quantity
      from public.sales_returns
      where sales_order_id = p_order_id
        and return_type = 'exchange'
        and replacement_product_id is not null
      group by replacement_product_id
    loop
      update public.products
      set stock_quantity = stock_quantity + v_return.replacement_quantity
      where id = v_return.replacement_product_id;
    end loop;
  end if;

  delete from public.sales_returns where sales_order_id = p_order_id;
  delete from public.sales_payments where order_id = p_order_id;
  delete from public.sales_order_items where order_id = p_order_id;
  delete from public.sales_orders where id = p_order_id;

  return jsonb_build_object('deleted', true, 'order_number', v_order.order_number);
end;
$$;

revoke all on function public.delete_sales_order(uuid) from public;
grant execute on function public.delete_sales_order(uuid) to authenticated;

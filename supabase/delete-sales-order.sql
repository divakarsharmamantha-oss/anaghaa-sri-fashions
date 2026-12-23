-- Admin-only deletion of an accidental/test sales invoice.
-- Restores stock for confirmed/completed orders and cascades invoice items/payments.
create or replace function public.delete_sales_order(p_order_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  order_status text;
begin
  if coalesce(auth.jwt() -> 'app_metadata' ->> 'role','') <> 'admin' then
    raise exception 'Administrator access required';
  end if;

  select status into order_status
  from public.sales_orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'Invoice not found';
  end if;

  if order_status in ('confirmed','completed') then
    update public.products p
    set stock_quantity = p.stock_quantity + sold.qty
    from (
      select product_id, sum(quantity)::integer as qty
      from public.sales_order_items
      where order_id = p_order_id
      group by product_id
    ) sold
    where p.id = sold.product_id;
  end if;

  delete from public.sales_orders where id = p_order_id;
end;
$$;

grant execute on function public.delete_sales_order(uuid) to authenticated;

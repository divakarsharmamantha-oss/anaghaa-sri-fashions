-- Anaghaa Sri Fashions: purchase-cost snapshots for returns and exchanges
-- Apply after purchase-cost completion and returns/exchanges setup.
-- Existing return rows remain NULL and are intentionally flagged as incomplete historical cost data.

alter table public.sales_returns
  add column if not exists returned_unit_purchase_cost numeric(12,2),
  add column if not exists replacement_unit_purchase_cost numeric(12,2);

create or replace function public.record_sales_return(
  p_order_id uuid,
  p_returned_product_id uuid,
  p_returned_quantity integer,
  p_return_type text,
  p_reason text,
  p_refund_amount numeric default 0,
  p_replacement_product_id uuid default null,
  p_replacement_quantity integer default 0,
  p_notes text default null
)
returns jsonb
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_order public.sales_orders%rowtype;
  v_returned_product public.products%rowtype;
  v_replacement_product public.products%rowtype;
  v_sold_quantity integer;
  v_already_returned integer;
  v_new_returned_stock integer;
  v_new_replacement_stock integer;
  v_return_id uuid;
  v_return_number bigint;
  v_returned_unit_purchase_cost numeric(12,2);
  v_replacement_unit_purchase_cost numeric(12,2);
begin
  if coalesce(auth.jwt() -> 'app_metadata' ->> 'role','') <> 'admin' then
    raise exception 'Administrator access required.';
  end if;

  if p_returned_quantity is null or p_returned_quantity < 1 then
    raise exception 'Returned quantity must be at least 1.';
  end if;
  if p_return_type not in ('return','exchange') then
    raise exception 'Choose Return or Exchange.';
  end if;
  if coalesce(p_refund_amount,0) < 0 then
    raise exception 'Refund amount cannot be negative.';
  end if;
  if nullif(trim(coalesce(p_reason,'')),'') is null then
    raise exception 'Return reason is required.';
  end if;

  select * into v_order
  from public.sales_orders
  where id = p_order_id
  for update;

  if not found then
    raise exception 'Original invoice was not found.';
  end if;
  if v_order.status not in ('confirmed','completed') then
    raise exception 'Only confirmed or completed invoices can be returned.';
  end if;

  select * into v_returned_product
  from public.products
  where id = p_returned_product_id
  for update;

  if not found then
    raise exception 'Returned product was not found.';
  end if;
  if not coalesce(v_returned_product.stock_is_set,false) then
    raise exception 'Set opening stock for the returned product first.';
  end if;
  select purchase_cost into v_returned_unit_purchase_cost
  from public.product_purchase_costs
  where product_id = p_returned_product_id;


  select coalesce(sum(quantity),0)::integer into v_sold_quantity
  from public.sales_order_items
  where order_id = p_order_id and product_id = p_returned_product_id;

  if v_sold_quantity = 0 then
    raise exception 'This product is not included in the selected invoice.';
  end if;

  select coalesce(sum(returned_quantity),0)::integer into v_already_returned
  from public.sales_returns
  where sales_order_id = p_order_id and returned_product_id = p_returned_product_id;

  if p_returned_quantity > v_sold_quantity - v_already_returned then
    raise exception 'Return quantity exceeds the unreturned quantity on this invoice.';
  end if;

  if p_return_type = 'exchange' then
    if p_replacement_product_id is null or coalesce(p_replacement_quantity,0) < 1 then
      raise exception 'Choose a replacement product and quantity for an exchange.';
    end if;
    select * into v_replacement_product
    from public.products
    where id = p_replacement_product_id
    for update;
    if not found then
      raise exception 'Replacement product was not found.';
    end if;
    if not coalesce(v_replacement_product.stock_is_set,false) then
      raise exception 'Set opening stock for the replacement product first.';
    end if;
    select purchase_cost into v_replacement_unit_purchase_cost
    from public.product_purchase_costs
    where product_id = p_replacement_product_id;
    if v_replacement_product.id = v_returned_product.id then
      if v_replacement_product.stock_quantity < p_replacement_quantity then
        raise exception 'Insufficient stock for the replacement quantity.';
      end if;
      v_new_returned_stock := v_returned_product.stock_quantity + p_returned_quantity - p_replacement_quantity;
      if v_new_returned_stock < 0 then
        raise exception 'Insufficient stock for the exchange.';
      end if;
      update public.products set stock_quantity = v_new_returned_stock
      where id = v_returned_product.id;
      v_new_replacement_stock := v_new_returned_stock;
    else
      if v_replacement_product.stock_quantity < p_replacement_quantity then
        raise exception using message = 'Insufficient replacement stock. Available: ' || v_replacement_product.stock_quantity::text;
      end if;
      v_new_returned_stock := v_returned_product.stock_quantity + p_returned_quantity;
      v_new_replacement_stock := v_replacement_product.stock_quantity - p_replacement_quantity;
      update public.products set stock_quantity = v_new_returned_stock
      where id = v_returned_product.id;
      update public.products set stock_quantity = v_new_replacement_stock
      where id = v_replacement_product.id;
    end if;
  else
    v_new_returned_stock := v_returned_product.stock_quantity + p_returned_quantity;
    update public.products set stock_quantity = v_new_returned_stock
    where id = v_returned_product.id;
    p_replacement_product_id := null;
    p_replacement_quantity := 0;
    p_refund_amount := coalesce(p_refund_amount,0);
  end if;

  insert into public.sales_returns (
    sales_order_id, returned_product_id, returned_design_code,
    returned_quantity, return_type, reason, refund_amount,
    replacement_product_id, replacement_design_code,
    replacement_quantity, notes, returned_unit_purchase_cost, replacement_unit_purchase_cost
  ) values (
    p_order_id, v_returned_product.id, v_returned_product.design_code,
    p_returned_quantity, p_return_type, trim(p_reason), coalesce(p_refund_amount,0),
    p_replacement_product_id,
    case when p_replacement_product_id is null then null else v_replacement_product.design_code end,
    coalesce(p_replacement_quantity,0), nullif(trim(coalesce(p_notes,'')),''),
    v_returned_unit_purchase_cost,
    case when p_return_type='exchange' then v_replacement_unit_purchase_cost else null end
  )
  returning id, return_number into v_return_id, v_return_number;

  return jsonb_build_object(
    'id', v_return_id,
    'return_number', v_return_number,
    'returned_stock', v_new_returned_stock,
    'replacement_stock', v_new_replacement_stock
  );
end;
$$;



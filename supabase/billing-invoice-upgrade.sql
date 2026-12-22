-- Anaghaa Sri Fashions: billing and printable invoice upgrade
-- Run once in Supabase SQL Editor after the Sales & Orders setup.

ALTER TABLE public.sales_orders
  ADD COLUMN IF NOT EXISTS billing_date date;

UPDATE public.sales_orders
SET billing_date = (created_at AT TIME ZONE 'Asia/Kolkata')::date
WHERE billing_date IS NULL;

ALTER TABLE public.sales_orders
  ALTER COLUMN billing_date SET DEFAULT (CURRENT_TIMESTAMP AT TIME ZONE 'Asia/Kolkata')::date;

ALTER TABLE public.sales_orders
  ALTER COLUMN billing_date SET NOT NULL;

ALTER TABLE public.sales_order_items
  ADD COLUMN IF NOT EXISTS discount_per_unit numeric(12,2) NOT NULL DEFAULT 0
  CHECK (discount_per_unit >= 0);

GRANT SELECT, INSERT, UPDATE, DELETE
ON TABLE public.sales_orders, public.sales_order_items, public.sales_payments
TO authenticated;

GRANT USAGE, SELECT
ON SEQUENCE public.sales_orders_order_number_seq
TO authenticated;

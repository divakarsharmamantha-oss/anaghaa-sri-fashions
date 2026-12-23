-- Anaghaa Sri Fashions: Expense Entry
-- Run once in Supabase Dashboard > SQL Editor.
create table if not exists public.business_expenses (
  id uuid primary key default gen_random_uuid(),
  expense_date date not null default current_date,
  category text not null,
  description text not null,
  amount numeric(12,2) not null check (amount > 0),
  payment_method text not null default 'cash'
    check (payment_method in ('cash','upi','bank_transfer','other')),
  reference text,
  created_at timestamptz not null default now()
);

create index if not exists business_expenses_date_idx
  on public.business_expenses(expense_date desc);

alter table public.business_expenses enable row level security;

drop policy if exists "Admin manages business expenses" on public.business_expenses;
create policy "Admin manages business expenses" on public.business_expenses
  for all to authenticated
  using ((auth.jwt() -> 'app_metadata' ->> 'role') = 'admin')
  with check ((auth.jwt() -> 'app_metadata' ->> 'role') = 'admin');

grant select, insert, update, delete on public.business_expenses to authenticated;

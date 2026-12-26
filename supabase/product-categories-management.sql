-- Dynamic product category management for Anaghaa Sri Fashions.
-- Applied to the linked Supabase project. Safe to run again.
create table if not exists public.product_categories (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  is_active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create unique index if not exists product_categories_name_ci_uidx
  on public.product_categories (lower(name));

alter table public.product_categories enable row level security;
grant select on public.product_categories to anon, authenticated;
grant insert, update, delete on public.product_categories to authenticated;

drop policy if exists "Public can view active product categories" on public.product_categories;
create policy "Public can view active product categories"
  on public.product_categories for select to anon, authenticated
  using (is_active = true or ((auth.jwt()->'app_metadata'->>'role') = 'admin'));

drop policy if exists "Admins manage product categories" on public.product_categories;
create policy "Admins manage product categories"
  on public.product_categories for all to authenticated
  using ((auth.jwt()->'app_metadata'->>'role') = 'admin')
  with check ((auth.jwt()->'app_metadata'->>'role') = 'admin');

insert into public.product_categories(name, sort_order)
values ('Sarees',1),('Dresses',2),('Tops',3),('Nighties',4)
on conflict do nothing;

-- =====================================================================
-- Smartbasic · Ventas y stock — esquema de base de datos (Supabase)
-- Pégalo completo en Supabase → SQL Editor → New query → Run.
-- Se puede correr una sola vez en un proyecto nuevo.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- Quién es el dueño ----------
create table if not exists app_owners (email text primary key);
insert into app_owners values ('dueno@smartbasic.app') on conflict do nothing;

create or replace function is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select exists(
    select 1 from app_owners
    where lower(email) = lower(coalesce(auth.jwt()->>'email',''))
  );
$$;

-- ---------- Tablas ----------
create table products (
  id          text primary key,
  name        text not null,
  category    text not null default 'Otros',
  price_bcv   numeric(10,2),
  photo_url   text,
  active      boolean not null default true,
  sort        int not null default 100,
  min_stock   int,
  bundle      jsonb,            -- combo: [{"id":"taco-20w","qty":1},{"id":"cable-c","qty":1}]
  provisional boolean not null default false,  -- precio por confirmar
  created_at  timestamptz not null default now()
);

create table product_costs (     -- solo el dueño lo ve
  product_id text primary key references products(id) on delete cascade,
  cost_usdt  numeric(10,2) not null
);

create table stock_moves (       -- el stock es la suma de estos movimientos
  id         uuid primary key default gen_random_uuid(),
  product_id text not null references products(id) on delete cascade,
  qty        int not null,        -- positivo entra, negativo sale
  kind       text not null check (kind in ('inicial','compra','venta','anulacion','ajuste')),
  order_id   uuid,
  note       text,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index on stock_moves(product_id);
create index on stock_moves(order_id);

create table orders (
  id              uuid primary key default gen_random_uuid(),
  created_at      timestamptz not null default now(),
  day             date not null default (now() at time zone 'America/Caracas')::date,
  customer        text,
  phone           text,
  city            text,
  channel         text,
  delivery_method text,
  courier         text,
  guide           text,
  pay_method      text,
  status          text not null default 'por_entregar'
                  check (status in ('por_entregar','en_ruta','entregado','anulado')),
  total_bcv       numeric(12,2) not null default 0,
  factor          numeric(10,4),    -- tasa USDT / tasa BCV del momento de la venta
  note            text,
  created_by      uuid default auth.uid(),
  delivered_at    timestamptz
);
create index on orders(day);

create table order_items (
  id         uuid primary key default gen_random_uuid(),
  order_id   uuid not null references orders(id) on delete cascade,
  product_id text references products(id) on delete set null,
  name       text not null,
  qty        int not null,
  price_bcv  numeric(10,2) not null
);
create index on order_items(order_id);

create table chats (
  id         uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  day        date not null default (now() at time zone 'America/Caracas')::date,
  channel    text,
  product_id text references products(id) on delete set null,
  result     text not null check (result in ('vendio','no_cerro','seguimiento')),
  reason     text,
  note       text,
  created_by uuid default auth.uid()
);

create table expenses (          -- solo el dueño
  id          uuid primary key default gen_random_uuid(),
  created_at  timestamptz not null default now(),
  day         date not null default (now() at time zone 'America/Caracas')::date,
  concept     text,
  category    text,
  amount_usdt numeric(10,2) not null
);

create table settings (
  id              int primary key default 1 check (id = 1),
  tasa_bcv        numeric(10,2) not null default 917.78,
  tasa_usdt       numeric(10,2) not null default 1073.39,
  tasa_fecha      date default '2026-11-19',
  meta_base       numeric(10,2) default 2000,
  meta_techo      numeric(10,2) default 3000,
  meta_desde      date default '2026-11-23',
  meta_hasta      date default '2026-12-24',
  andres_base_bcv numeric(10,2) default 100,
  andres_pct      numeric(5,2) default 5,
  umbral          int default 4,
  couriers        text[] default array['Delivery 1','Delivery 2','Delivery 3','Delivery 4','Delivery 5'],
  owner_whatsapp  text
);
insert into settings(id) values (1) on conflict do nothing;

-- ---------- Stock disponible ----------
create view product_stock with (security_invoker = true) as
  select p.id as product_id, coalesce(sum(m.qty),0)::int as available
  from products p left join stock_moves m on m.product_id = p.id
  group by p.id;

-- ---------- Registrar una venta (descuenta stock de forma segura) ----------
create or replace function create_order(p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_order uuid;
  it      jsonb;
  comp    jsonb;
  pr      products;
  q       int;
  price   numeric;
  total   numeric := 0;
  f       numeric;
  r       record;
begin
  if auth.uid() is null then raise exception 'Sesión vencida. Vuelve a entrar.'; end if;
  if jsonb_array_length(coalesce(p->'items','[]'::jsonb)) = 0 then
    raise exception 'El pedido no tiene productos.';
  end if;

  perform pg_advisory_xact_lock(4242);   -- una venta a la vez: evita vender lo mismo dos veces
  create temp table _need(product_id text, qty int) on commit drop;

  for it in select * from jsonb_array_elements(p->'items') loop
    select * into pr from products where id = it->>'product_id';
    if not found then raise exception 'Un producto ya no existe.'; end if;
    q := (it->>'qty')::int;
    price := (it->>'price_bcv')::numeric;
    if q is null or q <= 0 then raise exception 'Cantidad inválida en %.', pr.name; end if;
    if price is null or price <= 0 then raise exception '% no tiene precio.', pr.name; end if;
    if pr.bundle is not null then
      for comp in select * from jsonb_array_elements(pr.bundle) loop
        insert into _need values (comp->>'id', (comp->>'qty')::int * q);
      end loop;
    else
      insert into _need values (pr.id, q);
    end if;
    total := total + q * price;
  end loop;

  for r in
    select n.product_id, sum(n.qty) as needed,
           coalesce((select sum(m.qty) from stock_moves m where m.product_id = n.product_id),0) as av
    from _need n group by n.product_id
  loop
    if r.av < r.needed then
      raise exception 'No hay stock suficiente de %: quedan %.',
        (select name from products where id = r.product_id), r.av;
    end if;
  end loop;

  select tasa_usdt / nullif(tasa_bcv,0) into f from settings where id = 1;

  insert into orders(customer, phone, city, channel, delivery_method, pay_method, note, total_bcv, factor)
  values (p->>'customer', p->>'phone', p->>'city', p->>'channel', p->>'delivery_method',
          p->>'pay_method', p->>'note', total, f)
  returning id into v_order;

  insert into order_items(order_id, product_id, name, qty, price_bcv)
  select v_order, x->>'product_id', (select name from products where id = x->>'product_id'),
         (x->>'qty')::int, (x->>'price_bcv')::numeric
  from jsonb_array_elements(p->'items') x;

  insert into stock_moves(product_id, qty, kind, order_id)
  select product_id, -sum(qty), 'venta', v_order from _need group by product_id;

  return v_order;
end $$;

-- ---------- Anular una venta (devuelve el stock) ----------
create or replace function cancel_order(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Sesión vencida.'; end if;
  update orders set status = 'anulado' where id = p_id and status <> 'anulado';
  if not found then raise exception 'El pedido no existe o ya estaba anulado.'; end if;
  insert into stock_moves(product_id, qty, kind, order_id, note)
  select product_id, -qty, 'anulacion', p_id, 'Venta anulada'
  from stock_moves where order_id = p_id and kind = 'venta';
end $$;

revoke execute on function create_order(jsonb) from public, anon;
revoke execute on function cancel_order(uuid)  from public, anon;
grant  execute on function create_order(jsonb) to authenticated;
grant  execute on function cancel_order(uuid)  to authenticated;
grant  execute on function is_owner()          to authenticated;

-- ---------- Acceso por la API (solo usuarios con sesión) ----------
revoke all on all tables in schema public from anon;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant select on product_stock to authenticated;

-- ---------- Permisos (RLS) ----------
alter table app_owners    enable row level security;
alter table products      enable row level security;
alter table product_costs enable row level security;
alter table stock_moves   enable row level security;
alter table orders        enable row level security;
alter table order_items   enable row level security;
alter table chats         enable row level security;
alter table expenses      enable row level security;
alter table settings      enable row level security;

create policy "dueño ve dueños" on app_owners for select to authenticated using (is_owner());

create policy "todos leen productos"   on products for select to authenticated using (true);
create policy "dueño crea productos"   on products for insert to authenticated with check (is_owner());
create policy "dueño edita productos"  on products for update to authenticated using (is_owner());
create policy "dueño borra productos"  on products for delete to authenticated using (is_owner());

create policy "dueño maneja costos" on product_costs for all to authenticated using (is_owner()) with check (is_owner());

create policy "todos leen movimientos"      on stock_moves for select to authenticated using (true);
create policy "dueño registra movimientos"  on stock_moves for insert to authenticated with check (is_owner() and kind in ('compra','ajuste','inicial'));

create policy "todos leen pedidos"   on orders for select to authenticated using (true);
create policy "equipo avanza pedidos" on orders for update to authenticated
  using (status <> 'anulado') with check (status in ('por_entregar','en_ruta','entregado'));
create policy "dueño borra pedidos"  on orders for delete to authenticated using (is_owner());

create policy "todos leen items" on order_items for select to authenticated using (true);

create policy "todos leen chats"     on chats for select to authenticated using (true);
create policy "equipo registra chats" on chats for insert to authenticated with check (true);
create policy "dueño borra chats"    on chats for delete to authenticated using (is_owner());

create policy "dueño maneja gastos" on expenses for all to authenticated using (is_owner()) with check (is_owner());

create policy "todos leen config"  on settings for select to authenticated using (true);
create policy "dueño edita config" on settings for update to authenticated using (is_owner());

-- ---------- Fotos de productos (Storage) ----------
insert into storage.buckets (id, name, public) values ('productos','productos', true)
on conflict (id) do nothing;

create policy "fotos se ven"         on storage.objects for select using (bucket_id = 'productos');
create policy "dueño sube fotos"     on storage.objects for insert to authenticated with check (bucket_id = 'productos' and public.is_owner());
create policy "dueño cambia fotos"   on storage.objects for update to authenticated using (bucket_id = 'productos' and public.is_owner());
create policy "dueño borra fotos"    on storage.objects for delete to authenticated using (bucket_id = 'productos' and public.is_owner());

-- =====================================================================
-- Productos precargados (inventario al 22 nov + pedido del 27 nov)
-- Costos en USDT incluyen un estimado del envío del proveedor (~$4 BCV/kg).
-- Si ya vendiste algo, corrige el stock en la app: Stock → Editar → Ajustar.
-- =====================================================================
insert into products (id, name, category, price_bcv, sort, provisional, bundle) values
  ('airpods-pro-2',    'AirPods Pro 2',                        'Audio',      25, 1,  false, null),
  ('airpods-max-aaa',  'AirPods Max AAA',                      'Audio',      30, 2,  false, null),
  ('airpods-max-top',  'AirPods Max Top Quality',              'Audio',      80, 3,  false, null),
  ('watch-s10',        'Apple Watch Serie 10',                 'Relojes',    30, 10, false, null),
  ('watch-nike',       'Apple Watch Series Nike',              'Relojes',    35, 11, false, null),
  ('kit-c',            'Cargador completo tipo C (taco + cable)', 'Carga',  12, 20, false, '[{"id":"taco-20w","qty":1},{"id":"cable-c","qty":1}]'),
  ('kit-lightning',    'Cargador completo Lightning (taco + cable)', 'Carga', 12, 21, true, '[{"id":"taco-20w","qty":1},{"id":"cable-lightning","qty":1}]'),
  ('taco-20w',         'Taco tipo C 20 W',                     'Carga',       6, 22, false, null),
  ('cable-c',          'Cable tipo C',                         'Carga',       6, 23, false, null),
  ('cable-lightning',  'Cable Lightning',                      'Carga',       6, 24, true,  null),
  ('battery-5k',       'Battery pack 5000 mAh',                'Carga',      15, 25, false, null),
  ('wallet',           'Apple Wallet',                         'Accesorios', 13, 30, false, null),
  ('funda-silicon',    'Funda de silicón (modelo por confirmar)', 'Forros',   6, 40, true,  null),
  ('forro-17promax',   'Forro iPhone 17 Pro Max',              'Forros',      6, 41, false, null),
  ('forro-16promax',   'Forro iPhone 16 Pro Max',              'Forros',      6, 42, false, null),
  ('forro-16',         'Forro iPhone 16',                      'Forros',      6, 43, false, null),
  ('forro-15promax',   'Forro iPhone 15 Pro Max',              'Forros',      6, 44, false, null),
  ('forro-15pro',      'Forro iPhone 15 Pro',                  'Forros',      6, 45, false, null),
  ('forro-14promax',   'Forro iPhone 14 Pro Max',              'Forros',      6, 46, false, null),
  ('forro-14pro',      'Forro iPhone 14 Pro',                  'Forros',      6, 47, false, null),
  ('forro-12',         'Forro iPhone 12 / 12 Pro',             'Forros',      6, 48, false, null),
  ('forro-xr',         'Forro iPhone XR',                      'Forros',      6, 49, false, null);

insert into product_costs (product_id, cost_usdt) values
  ('airpods-pro-2', 10.40), ('airpods-max-aaa', 18.40), ('airpods-max-top', 57.40),
  ('watch-s10', 20.00), ('watch-nike', 21.00),
  ('taco-20w', 3.30), ('cable-c', 2.00), ('battery-5k', 7.50), ('wallet', 6.80),
  ('forro-17promax', 1.90), ('forro-16promax', 1.90), ('forro-16', 1.90), ('forro-15promax', 1.90),
  ('forro-15pro', 1.90), ('forro-14promax', 1.90), ('forro-14pro', 1.90), ('forro-12', 1.90), ('forro-xr', 1.90);
-- Faltan: costo de cable Lightning y de funda de silicón (cárgalos en la app).

insert into stock_moves (product_id, qty, kind, note) values
  ('airpods-pro-2', 10, 'inicial', 'Inventario 22 nov'),
  ('airpods-pro-2', 10, 'compra',  'Pedido 27 nov (ANC)'),
  ('airpods-max-aaa', 3, 'inicial', 'Inventario 22 nov'),
  ('airpods-max-top', 1, 'inicial', 'Inventario 22 nov'),
  ('watch-s10', 10, 'compra', 'Pedido 27 nov'),
  ('watch-nike', 1, 'inicial', 'Inventario 22 nov'),
  ('taco-20w', 1, 'inicial', 'Inventario 22 nov'),
  ('taco-20w', 20, 'compra', 'Pedido 27 nov'),
  ('cable-c', 4, 'inicial', 'Inventario 22 nov'),
  ('cable-c', 10, 'compra', 'Pedido 27 nov'),
  ('cable-lightning', 20, 'compra', 'Pedido 27 nov'),
  ('battery-5k', 4, 'inicial', 'Inventario 22 nov'),
  ('wallet', 3, 'inicial', 'Inventario 22 nov'),
  ('funda-silicon', 50, 'compra', 'Pedido 27 nov'),
  ('forro-17promax', 2, 'inicial', 'Inventario 22 nov'),
  ('forro-16promax', 3, 'inicial', 'Inventario 22 nov'),
  ('forro-16', 2, 'inicial', 'Inventario 22 nov'),
  ('forro-15promax', 2, 'inicial', 'Inventario 22 nov'),
  ('forro-15pro', 3, 'inicial', 'Inventario 22 nov'),
  ('forro-14promax', 3, 'inicial', 'Inventario 22 nov'),
  ('forro-14pro', 3, 'inicial', 'Inventario 22 nov'),
  ('forro-12', 1, 'inicial', 'Inventario 22 nov'),
  ('forro-xr', 2, 'inicial', 'Inventario 22 nov');

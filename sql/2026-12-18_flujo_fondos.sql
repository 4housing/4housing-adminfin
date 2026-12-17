-- ============================================================================
-- Administración y Finanzas — Flujo de fondos
-- ============================================================================
-- Correr en Supabase wcpkpwxhqdcdljfwzcmy. Idempotente.
-- Lo que hace (pedido de Pablo, 17/12/2026; reemplaza los artifacts de Alexis
-- «Cuánta plata se necesita» y «Escenarios de flujo de fondos»):
--   * Sección nueva 'flujo' en Administración, APAGADA por defecto (como 'tareas_todas'):
--     solo la ve quien Dirección tilde a mano en el portal.
--   * Una "foto" por cada lectura de las conciliaciones de 03. BANCOS (SharePoint, por la
--     Edge Function flujo-bancos): saldo HOY de cada banco y los movimientos PROYECTADOS.
--     Se guardan las últimas 12 fotos.
--   * Correcciones de movimientos (fecha, importe, excluir) que se mantienen entre fotos.
--   * Hasta 3 escenarios compartidos (diferir pagos, mover cobranzas, descontar cheques,
--     préstamo) y la configuración (TC para pasar a pesos los cobros en USD del plan).
-- ============================================================================

-- 1) Permisos: 'flujo' no se da por defecto (igual que 'tareas_todas')
create or replace function public.adminfin_puede_ver(p_sec text)
 returns boolean language plpgsql stable security definer set search_path to 'public'
as $function$
begin
  return public.es_direccion() or exists (
    select 1 from public.perfiles p join public.perfiles_sector ps on ps.perfil_id = p.id
     where p.id = auth.uid() and p.activo and ps.sector = 'adminfin'::public.sector_portal
       and case when jsonb_typeof(ps.permisos -> 'ver') = 'array' then (ps.permisos -> 'ver') ? p_sec
                else p_sec not in ('tareas_todas', 'flujo') end);
end $function$;

create or replace function public.adminfin_puede_editar(p_sec text)
 returns boolean language plpgsql stable security definer set search_path to 'public'
as $function$
begin
  return public.es_direccion() or exists (
    select 1 from public.perfiles p join public.perfiles_sector ps on ps.perfil_id = p.id
     where p.id = auth.uid() and p.activo and ps.sector = 'adminfin'::public.sector_portal
       and lower(coalesce(ps.cargo, '')) not in ('lector', 'lectura')
       and case when jsonb_typeof(ps.permisos -> 'ver') = 'array' then (ps.permisos -> 'ver') ? p_sec else p_sec not in ('tareas_todas', 'flujo') end
       and case when jsonb_typeof(ps.permisos -> 'editar') = 'array' then (ps.permisos -> 'editar') ? p_sec
                else lower(coalesce(ps.cargo, '')) <> 'editor' and p_sec not in ('tareas_todas', 'flujo') end);
end $function$;

-- 2) Fotos de los bancos y sus movimientos proyectados
create table if not exists public.flujo_fotos (
  id          bigint generated always as identity primary key,
  creado_en   timestamptz not null default now(),
  creado_por  text,
  hoy         date not null,
  bancos      jsonb not null default '[]'::jsonb,   -- [{banco, moneda, archivo, modificado, por, saldo_hoy, fecha_hoy, filas}]
  nota        text
);
create table if not exists public.flujo_movs (
  id         bigint generated always as identity primary key,
  foto_id    bigint not null references public.flujo_fotos(id) on delete cascade,
  banco      text not null,
  moneda     text not null default 'ARS',
  fila       int,
  fecha      date not null,          -- VTO del Excel
  emision    date,
  numero     text,
  cod        text,
  nombre     text,
  cuit       text,
  categoria  text,                   -- "G-Pago a Proveedores"
  letra      text,                   -- "G"
  if_cc      text,
  oc_pe      text,
  detalle    text,
  accion     text,
  monto      numeric(18,2),          -- columna MONTO
  efecto     numeric(18,2) not null, -- efecto en el saldo (MONTO menos impuestos bancarios)
  cheque     boolean not null default false,
  clave      text not null           -- identifica el movimiento entre fotos (para las correcciones)
);
create index if not exists flujo_movs_foto on public.flujo_movs (foto_id);

-- deja solo las últimas 12 fotos
create or replace function public.flujo_fotos_recortar() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from public.flujo_fotos where id not in (select id from public.flujo_fotos order by id desc limit 12);
  return null;
end $$;
drop trigger if exists trg_flujo_fotos_recortar on public.flujo_fotos;
create trigger trg_flujo_fotos_recortar after insert on public.flujo_fotos for each statement execute function public.flujo_fotos_recortar();

-- 3) Correcciones, escenarios y configuración
create table if not exists public.flujo_ajustes (
  clave          text primary key,
  fecha          date,
  efecto         numeric(18,2),
  excluir        boolean not null default false,
  nota           text,
  por            text,
  actualizado_en timestamptz not null default now()
);
create table if not exists public.flujo_escenarios (
  id             int primary key check (id between 1 and 3),
  nombre         text not null,
  config         jsonb not null default '{}'::jsonb,
  por            text,
  actualizado_en timestamptz not null default now()
);
create table if not exists public.flujo_config (clave text primary key, valor text not null);
insert into public.flujo_config (clave, valor) values ('tc_usd', '1650') on conflict (clave) do nothing;

-- 4) RLS: solo quien tiene 'flujo' en Administración
do $$
declare t text;
begin
  foreach t in array array['flujo_fotos','flujo_movs','flujo_ajustes','flujo_escenarios','flujo_config'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);
    execute format('drop policy if exists %I on public.%I', t || '_sel', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.adminfin_puede_ver(''flujo''))', t || '_sel', t);
    execute format('drop policy if exists %I on public.%I', t || '_ins', t);
    execute format('create policy %I on public.%I for insert to authenticated with check (public.adminfin_puede_editar(''flujo''))', t || '_ins', t);
    execute format('drop policy if exists %I on public.%I', t || '_upd', t);
    execute format('create policy %I on public.%I for update to authenticated using (public.adminfin_puede_editar(''flujo'')) with check (public.adminfin_puede_editar(''flujo''))', t || '_upd', t);
    execute format('drop policy if exists %I on public.%I', t || '_del', t);
    execute format('create policy %I on public.%I for delete to authenticated using (public.adminfin_puede_editar(''flujo''))', t || '_del', t);
  end loop;
end $$;

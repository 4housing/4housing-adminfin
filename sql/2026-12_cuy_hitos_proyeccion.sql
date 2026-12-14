-- =====================================================================
-- Administración y Finanzas · Contabilidad UY — Resultados: hitos por facturar de la proyección (dic 2026)
-- Proyecto Supabase: wcpkpwxhqdcdljfwzcmy. Correr A MANO en el SQL Editor (después de 2026-10_contabilidad_uy.sql,
-- que crea la función adminfin_contabilidad_uy_audit). Orden de deploy: primero este SQL, después el HTML.
--
-- Qué hace:
--   Tabla adminfin_cuy_hitos: un renglón por hito de la proyección (nombre, neto en US$, costo estimado en US$ y si
--   se suma). Es solo una proyección: no genera asientos ni toca los cierres. No lleva datos: los hitos se cargan
--   desde la app (Contabilidad UY → Resultados → Proyección).
--   Acceso: igual que el resto de Contabilidad UY (RLS para authenticated; ver = sector adminfin, editar = puede editar).
--
-- Reversible:
--   drop table public.adminfin_cuy_hitos;
-- =====================================================================

begin;

create table if not exists public.adminfin_cuy_hitos (
  id               uuid primary key default gen_random_uuid(),
  orden            integer not null default 0,
  nombre           text not null default '',
  neto_usd         numeric,                       -- neto sin IVA, en US$
  costo_usd        numeric,                       -- costo / gasto estimado asociado, en US$ (opcional)
  sumar            boolean not null default true, -- si entra en la proyección
  creado_en        timestamptz not null default now(),
  creado_por       text,
  actualizado_en   timestamptz not null default now(),
  actualizado_por  text
);

drop trigger if exists adminfin_cuy_hitos_audit on public.adminfin_cuy_hitos;
create trigger adminfin_cuy_hitos_audit before insert or update on public.adminfin_cuy_hitos
  for each row execute function public.adminfin_contabilidad_uy_audit();

alter table public.adminfin_cuy_hitos enable row level security;
revoke all on public.adminfin_cuy_hitos from anon;
grant select, insert, update, delete on public.adminfin_cuy_hitos to authenticated;

drop policy if exists adminfin_cuyhit_sel on public.adminfin_cuy_hitos;
drop policy if exists adminfin_cuyhit_ins on public.adminfin_cuy_hitos;
drop policy if exists adminfin_cuyhit_upd on public.adminfin_cuy_hitos;
drop policy if exists adminfin_cuyhit_del on public.adminfin_cuy_hitos;
create policy adminfin_cuyhit_sel on public.adminfin_cuy_hitos for select to authenticated
  using (public.tiene_sector('adminfin'::public.sector_portal));
create policy adminfin_cuyhit_ins on public.adminfin_cuy_hitos for insert to authenticated
  with check (public.puede_editar_sector('adminfin'::public.sector_portal));
create policy adminfin_cuyhit_upd on public.adminfin_cuy_hitos for update to authenticated
  using (public.puede_editar_sector('adminfin'::public.sector_portal))
  with check (public.puede_editar_sector('adminfin'::public.sector_portal));
create policy adminfin_cuyhit_del on public.adminfin_cuy_hitos for delete to authenticated
  using (public.puede_editar_sector('adminfin'::public.sector_portal));

commit;

-- Verificación: tiene que salir la tabla con RLS activa (true)
select relname, relrowsecurity from pg_class where relname = 'adminfin_cuy_hitos';

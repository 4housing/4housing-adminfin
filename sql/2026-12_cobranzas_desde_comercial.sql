-- ============================================================================
-- Administración y Finanzas — Cobranzas se muda del CRM Comercial a esta app.
-- ============================================================================
-- Correr en el proyecto Supabase wcpkpwxhqdcdljfwzcmy (SQL Editor), ANTES de
-- publicar la sección Cobranzas en esta app y de sacarla del CRM. Idempotente.
--
-- Criterio (Pablo, 16/12/2026): Cobranzas es trabajo de Administración
-- (facturación y cobranza). Comercial solo da el input: crea la cobranza al
-- ganar una OE y carga el plan de cobro (cobro_plan). Nadie más toca ese input.
--
--   tabla               Comercial (fhcomercial)        Administración (sección 'cobranzas')
--   cobranzas           lee + CREA (al ganar)          lee + edita (factura, fecha, datos)
--   pagos               lee                            lee + edita
--   adicionales         lee                            lee + edita
--   gestiones_cobranza  lee                            lee + edita
--   cobro_plan          lee + edita (su input)         lee + marca estado de cada cobro (RPC)
--
-- Permiso nuevo de sección: 'cobranzas' (adminfin_puede_ver / adminfin_puede_editar).
-- Quien no tiene listas guardadas en el portal lo recibe solo (como el resto de
-- las secciones); a quien tiene listas explícitas hay que tildárselo en Usuarios.
-- ============================================================================

-- 1) cobranzas -----------------------------------------------------------------
drop policy if exists cobranzas_fhcomercial        on public.cobranzas;
drop policy if exists cobranzas_solo_editores_ins  on public.cobranzas;
drop policy if exists cobranzas_solo_editores_upd  on public.cobranzas;
drop policy if exists cobranzas_solo_editores_del  on public.cobranzas;
drop policy if exists cobranzas_sel on public.cobranzas;
drop policy if exists cobranzas_ins on public.cobranzas;
drop policy if exists cobranzas_upd on public.cobranzas;
drop policy if exists cobranzas_del on public.cobranzas;
create policy cobranzas_sel on public.cobranzas for select to authenticated
  using (public.tiene_sector('fhcomercial') or public.adminfin_puede_ver('cobranzas'));
create policy cobranzas_ins on public.cobranzas for insert to authenticated
  with check (public.puede_editar_sector('fhcomercial') or public.adminfin_puede_editar('cobranzas'));
create policy cobranzas_upd on public.cobranzas for update to authenticated
  using (public.adminfin_puede_editar('cobranzas')) with check (public.adminfin_puede_editar('cobranzas'));
create policy cobranzas_del on public.cobranzas for delete to authenticated
  using (public.adminfin_puede_editar('cobranzas'));

-- 2) pagos, adicionales, gestiones_cobranza: solo Administración escribe -------
do $$
declare t text;
begin
  foreach t in array array['pagos','adicionales','gestiones_cobranza'] loop
    execute format('drop policy if exists %I on public.%I', t||'_fhcomercial', t);
    execute format('drop policy if exists %I on public.%I', t||'_solo_editores_ins', t);
    execute format('drop policy if exists %I on public.%I', t||'_solo_editores_upd', t);
    execute format('drop policy if exists %I on public.%I', t||'_solo_editores_del', t);
    execute format('drop policy if exists %I on public.%I', t||'_sel', t);
    execute format('drop policy if exists %I on public.%I', t||'_ins', t);
    execute format('drop policy if exists %I on public.%I', t||'_upd', t);
    execute format('drop policy if exists %I on public.%I', t||'_del', t);
    execute format('create policy %I on public.%I for select to authenticated using (public.tiene_sector(''fhcomercial'') or public.adminfin_puede_ver(''cobranzas''))', t||'_sel', t);
    execute format('create policy %I on public.%I for insert to authenticated with check (public.adminfin_puede_editar(''cobranzas''))', t||'_ins', t);
    execute format('create policy %I on public.%I for update to authenticated using (public.adminfin_puede_editar(''cobranzas'')) with check (public.adminfin_puede_editar(''cobranzas''))', t||'_upd', t);
    execute format('create policy %I on public.%I for delete to authenticated using (public.adminfin_puede_editar(''cobranzas''))', t||'_del', t);
  end loop;
end $$;

-- 3) Plan de cobro y entidades: Administración los lee por sección -------------
drop policy if exists cobro_plan_sel on public.cobro_plan;
create policy cobro_plan_sel on public.cobro_plan for select to authenticated
  using (public.tiene_sector('fhcomercial') or public.adminfin_puede_ver('cobranzas'));
drop policy if exists cobro_entidades_sel on public.cobro_entidades;
create policy cobro_entidades_sel on public.cobro_entidades for select to authenticated
  using (public.tiene_sector('fhcomercial') or public.tiene_sector('adminfin'));

-- Administración marca el avance de cada cobro del plan (facturado / cobrado) sin
-- poder tocar lo que cargó Comercial (montos, fechas, condiciones).
create or replace function public.cobro_plan_marcar(p_id uuid, p_estado text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.adminfin_puede_editar('cobranzas') then
    raise exception 'PLAN_COBRO: no tenés permiso para editar Cobranzas';
  end if;
  if p_estado not in ('pendiente','facturado','cobrado','anulado') then
    raise exception 'PLAN_COBRO: estado inválido';
  end if;
  update public.cobro_plan set estado = p_estado where id = p_id;
  if not found then raise exception 'PLAN_COBRO: no existe ese cobro'; end if;
end $$;
revoke all on function public.cobro_plan_marcar(uuid, text) from public, anon;
grant execute on function public.cobro_plan_marcar(uuid, text) to authenticated;

-- 4) Habilitar la sección a quienes hoy tienen listas explícitas en Administración
-- y trabajan cobranzas (Facturación: Santiago Cittar; Administración: Alexis Carranza).
-- Agrega 'cobranzas' a ver y editar sin tocar el resto de sus permisos.
update public.perfiles_sector ps
   set permisos = jsonb_set(
         jsonb_set(coalesce(ps.permisos,'{}'::jsonb), '{ver}',
           (select to_jsonb(array(select distinct x from jsonb_array_elements_text(coalesce(ps.permisos->'ver','[]'::jsonb)||'["cobranzas"]'::jsonb) x)))),
         '{editar}',
           (select to_jsonb(array(select distinct x from jsonb_array_elements_text(coalesce(ps.permisos->'editar','[]'::jsonb)||'["cobranzas"]'::jsonb) x))))
  from public.perfiles p
 where p.id = ps.perfil_id
   and ps.sector = 'adminfin'
   and p.email in ('facturacion@4housing.com.ar','administracion@4housing.com.ar')
   and jsonb_typeof(ps.permisos->'ver') = 'array'
   and jsonb_typeof(ps.permisos->'editar') = 'array';   -- sin lista de editar no se toca: agregar una lo restringiría

-- Rollback (vuelve a como estaba: Comercial edita todo, Administración no ve):
--   recrear <tabla>_fhcomercial (ALL, tiene_sector('fhcomercial')) y las restrictivas
--   <tabla>_solo_editores_{ins,upd,del} (puede_editar_sector('fhcomercial')) en las 4
--   tablas, y borrar las políticas <tabla>_{sel,ins,upd,del} y la función cobro_plan_marcar.

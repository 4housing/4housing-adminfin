-- =====================================================================
-- OG de Uruguay con / sin FAC (dic 2026) — etapa 2: Administración y Finanzas
-- Proyecto Supabase: wcpkpwxhqdcdljfwzcmy. Correr A MANO en el SQL Editor, DESPUÉS de
-- 4housing-compras/sql/2026-12_og_uruguay_fac.sql y ANTES de publicar los index.html de Compras y de adminfin.
--
-- 1) compras_transf_uy_registrar_fac(p_id): ahora registra también las FAC de Uruguay que se pagan en EFECTIVO
--    (pedido tipo 'factura_uy', estado 'FAC cargada': no se pide transferencia) y las FAC en $U:
--      · si la factura está en $U (moneda_fac = 'UYU') se registra en $U con los importes exactos del CFE
--        (total_fac / iva_fac); el equivalente en US$ de la OG queda anotado en observaciones;
--      · cuenta de pago: factura_uy → 'Efectivo USD'; transferencia en $U → 'Santander pesos'; resto → 'Santander USD'.
-- 2) compras_factura_uy_efectivo_sync(og_id) + trigger en compras_pagos: cuando Tesorería registra (o anula) pagos de una
--    OG que tiene FAC de Uruguay en efectivo, la factura en Contabilidad UY pasa a PAGADO (cuenta Efectivo USD, fecha
--    del último pago) o vuelve a PENDIENTE. Compara el % pagado de la OG contra el neto acumulado de sus FAC, con
--    una tolerancia del 1 %. Si algo falla, avisa (warning) pero NO frena el pago de Tesorería.
--    El movimiento de la caja «Efectivo USD» en Contabilidad UY lo genera la app de adminfin al abrir Contabilidad UY.
-- No crea tablas ni cambia policies.
--
-- Reversible:
--   drop trigger if exists compras_pagos_factura_uy on public.compras_pagos;
--   drop function if exists public.compras_pagos_factura_uy_trg();
--   drop function if exists public.compras_factura_uy_efectivo_sync(bigint);
--   y volver a correr 2026-11_transferencias_uy_finanzas.sql (versión anterior de compras_transf_uy_registrar_fac).
-- =====================================================================

begin;

-- 2) primero la función de sincronización (la usa la de registro)
create or replace function public.compras_factura_uy_efectivo_sync(p_og bigint)
returns void
language plpgsql security definer
set search_path = public
as $$
declare
  o public.compras_ogs;
  v_tot numeric; v_pct numeric; v_pag numeric; v_fecha date; v_acum numeric := 0; v_neto numeric;
  r record;
begin
  if p_og is null then return; end if;
  select * into o from public.compras_ogs where id = p_og;
  if not found then return; end if;
  if not exists (select 1 from public.compras_solicitudes_pago
                  where og_id = p_og and tipo = 'factura_uy' and cuy_comprobante_id is not null and estado <> 'Cancelada') then return; end if;
  select sum(coalesce((e->>'cant')::numeric,0) * coalesce((e->>'precio_unit')::numeric,0) * (1 - coalesce((e->>'bonif_pct')::numeric,0)/100))
    into v_tot from jsonb_array_elements(coalesce(o.items,'[]'::jsonb)) e;
  v_tot := coalesce(nullif(v_tot,0), o.monto_total) * (1 - coalesce(o.bonif_pct,0)/100);
  if coalesce(v_tot,0) <= 0 then return; end if;
  select coalesce(sum(coalesce(pct, case when moneda_pago = 'USD' then importe_pago / v_tot * 100 end, 0)), 0), max(fecha)
    into v_pct, v_fecha from public.compras_pagos where og_id = p_og and estado_op = 'Pagada';
  v_pag := v_tot * v_pct / 100;
  for r in select * from public.compras_solicitudes_pago
            where og_id = p_og and tipo = 'factura_uy' and cuy_comprobante_id is not null and estado <> 'Cancelada'
            order by fac_fecha, id loop
    v_neto := greatest(coalesce(r.monto,0) - coalesce(r.iva,0), 0);
    v_acum := v_acum + v_neto;
    if v_pag + greatest(0.01, v_tot * 0.01) >= v_acum then
      update public.adminfin_contabilidad_uy
         set estado_pago = 'PAGADO', fecha_pago = coalesce(v_fecha, current_date), cuenta = 'Efectivo USD'
       where id = r.cuy_comprobante_id and coalesce(estado_pago,'') <> 'PAGADO';
    else
      update public.adminfin_contabilidad_uy
         set estado_pago = 'PENDIENTE', fecha_pago = null
       where id = r.cuy_comprobante_id and estado_pago = 'PAGADO' and cuenta = 'Efectivo USD';
    end if;
  end loop;
end $$;
revoke all on function public.compras_factura_uy_efectivo_sync(bigint) from public, anon;

create or replace function public.compras_pagos_factura_uy_trg()
returns trigger
language plpgsql security definer
set search_path = public
as $$
begin
  begin
    if tg_op = 'DELETE' then
      perform public.compras_factura_uy_efectivo_sync(old.og_id);
    else
      perform public.compras_factura_uy_efectivo_sync(new.og_id);
      if tg_op = 'UPDATE' and old.og_id is distinct from new.og_id then perform public.compras_factura_uy_efectivo_sync(old.og_id); end if;
    end if;
  exception when others then
    raise warning 'compras_pagos_factura_uy_trg: %', sqlerrm;   -- nunca frena el pago de Tesorería
  end;
  return null;
end $$;
revoke all on function public.compras_pagos_factura_uy_trg() from public, anon;
drop trigger if exists compras_pagos_factura_uy on public.compras_pagos;
create trigger compras_pagos_factura_uy after insert or update or delete on public.compras_pagos
  for each row execute function public.compras_pagos_factura_uy_trg();

-- 1) registrar la FAC (reemplaza la versión de 2026-11_transferencias_uy_finanzas.sql)
create or replace function public.compras_transf_uy_registrar_fac(p_id bigint)
returns public.compras_solicitudes_pago
language plpgsql security definer
set search_path = public
as $$
declare
  v_autor text := coalesce((select nullif(p.email,'') from public.perfiles p where p.id = auth.uid()), auth.jwt()->>'email', '');
  s   public.compras_solicitudes_pago;
  pv  public.adminfin_cuy_proveedores;
  v_og_num text;
  v_id text;
  v_iva numeric;
  v_uyu boolean;
  v_cuenta text;
begin
  if not public.puede_editar_sector('adminfin'::public.sector_portal) then
    raise exception 'Sin permiso de edición en Administración y Finanzas';
  end if;
  select * into s from public.compras_solicitudes_pago where id = p_id for update;
  if not found then raise exception 'No existe el pedido %', p_id; end if;
  if s.tipo not in ('transferencia_uy', 'factura_uy') then raise exception 'El pedido % no es una FAC de Uruguay', p_id; end if;
  if s.cuy_comprobante_id is not null then return s; end if;            -- ya registrada: no se duplica
  -- 'FAC cargada' solo se registra si es una FAC de Uruguay que se paga en efectivo (factura_uy); una transferencia espera su pedido
  if s.estado = 'Cancelada' or (s.estado = 'FAC cargada' and s.tipo <> 'factura_uy') then return s; end if;

  select * into pv from public.adminfin_cuy_proveedores where upper(btrim(codigo)) = upper(btrim(coalesce(s.proveedor_cod,'')));
  select numero::text into v_og_num from public.compras_ogs where id = s.og_id;
  v_iva := coalesce(s.iva, 0);
  v_uyu := coalesce(s.moneda_fac, 'USD') = 'UYU';        -- la factura (CFE) está en $U: se registra en $U con los importes exactos del CFE
  v_cuenta := case when s.tipo = 'factura_uy' then 'Efectivo USD' when v_uyu then 'Santander pesos' else 'Santander USD' end;

  insert into public.adminfin_contabilidad_uy
    (fecha, periodo, proveedor, proveedor_cod, rut_emisor, tipo_cfe, serie_numero, concepto, rubro, proyecto,
     origen_moneda, neto_usd, iva_usd, total_usd, neto_uyu, iva_uyu, total_uyu, estado_pago, cuenta, observaciones)
  values
    (coalesce(s.fac_fecha, current_date),
     to_char(coalesce(s.fac_fecha, current_date), 'YYYYMM')::int,
     coalesce(nullif(pv.nombre,''), nullif(s.proveedor,''), s.proveedor_cod, '(sin proveedor)'),
     nullif(btrim(coalesce(s.proveedor_cod,'')),''),
     coalesce(nullif(pv.rut,''), s.rut_emisor),
     'e-Factura',
     s.nro_factura,
     'OG ' || coalesce(v_og_num, s.og_id::text, '—') || ' · transferencia pedida por Compras',
     nullif(pv.rubro,''),
     nullif(s.proyecto_cod,''),
     case when v_uyu then 'UYU' else 'USD' end,
     case when v_uyu then null else round(coalesce(s.monto,0) - v_iva, 2) end,
     case when v_uyu then null else round(v_iva, 2) end,
     case when v_uyu then null else round(coalesce(s.monto,0), 2) end,
     case when v_uyu then round(coalesce(s.total_fac,0) - coalesce(s.iva_fac,0), 2) end,
     case when v_uyu then round(coalesce(s.iva_fac,0), 2) end,
     case when v_uyu then round(coalesce(s.total_fac,0), 2) end,
     'PENDIENTE', v_cuenta,
     'Pedido de Compras N° ' || s.id || ' (OG ' || coalesce(v_og_num, s.og_id::text, '—') || ', comprador ' || coalesce(s.comprador,'—') || ')'
       || case when v_uyu then ' · FAC en $U: US$ ' || coalesce(s.monto,0) || ' en la OG (TC $U ' || coalesce(s.tc_uyu::text,'—') || ' por US$, lo escribió el comprador)' else '' end
       || case when s.tipo = 'factura_uy' then ' · se paga en efectivo (caja US$ de Tesorería)' else '' end
       || case when pv.codigo is null then ' · proveedor sin dar de alta en el diccionario UY' else '' end)
  returning id into v_id;

  update public.compras_solicitudes_pago
     set cuy_comprobante_id = v_id, og_numero = coalesce(og_numero, v_og_num),
         historial = coalesce(historial,'[]'::jsonb) || jsonb_build_array(jsonb_build_object('fecha', now(), 'autor', v_autor,
                     'texto', 'Factura registrada en Contabilidad UY (' || v_id || ').')),
         actualizado_en = now()
   where id = p_id returning * into s;
  -- FAC en efectivo: si Tesorería ya había pagado la OG, la factura nace PAGADO
  if s.tipo = 'factura_uy' then
    perform public.compras_factura_uy_efectivo_sync(s.og_id);
    select * into s from public.compras_solicitudes_pago where id = p_id;
  end if;
  return s;
end $$;
revoke all on function public.compras_transf_uy_registrar_fac(bigint) from public, anon;
grant execute on function public.compras_transf_uy_registrar_fac(bigint) to authenticated;

commit;

-- Verificación: tienen que aparecer las 3 funciones y el trigger
select 'función' as que, proname as nombre from pg_proc
where pronamespace = 'public'::regnamespace
  and proname in ('compras_transf_uy_registrar_fac','compras_factura_uy_efectivo_sync','compras_pagos_factura_uy_trg')
union all
select 'trigger', tgname from pg_trigger where tgname = 'compras_pagos_factura_uy' and not tgisinternal
order by 1, 2;

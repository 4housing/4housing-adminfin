-- =====================================================================
-- N° de asiento de Tesorería (OP de Compras) alimentado desde Contabilidad UY.
--
-- Las OG de Uruguay pagadas por Santander UY generan una OP en Tesorería (compras_pagos) que quedaba «Pendiente» de asiento,
-- pero esos asientos se cargan desde Contabilidad UY. Este SQL copia solo el N° de asiento del PAGO (el movimiento del banco
-- vinculado a la factura de esa OG) a la OP, y la OP pasa a «Registrado» sin cargarlo a mano.
--
-- Cadena: OP (compras_pagos.id) ← compras_solicitudes_pago.compras_pago_id / cuy_comprobante_id ← adminfin_cuy_aplicaciones
--         (factura ↔ movimiento) ← adminfin_cuy_movimientos.asiento_num.
-- Cuándo se copia:
--   · al guardar / cambiar el N° de asiento de un movimiento (también el que se copia a todos los del mismo día en Asientos);
--   · al vincular un pago a una factura (Facturas), si el movimiento ya tiene N°.
-- Solo completa la OP si está vacía o si tenía el N° anterior del mismo movimiento (corrección). Nunca pisa un N° distinto
-- cargado a mano en la OP y nunca borra: si se vacía el N° en Contabilidad UY, la OP queda como está.
-- Al final copia los N° ya existentes (retroactivo).
-- Orden de deploy: primero este SQL, después no hay HTML (no cambia la pantalla).
-- Reversible: drop trigger cuy_mov_asiento_op on public.adminfin_cuy_movimientos;
--             drop trigger cuy_apl_asiento_op on public.adminfin_cuy_aplicaciones;
--             drop function public.cuy_asiento_a_op(text, text), public.cuy_mov_asiento_op_trg(), public.cuy_apl_asiento_op_trg();
-- =====================================================================
begin;

-- Copia el N° del movimiento a las OP vinculadas. p_anterior = N° que tenía antes el movimiento (o null)
create or replace function public.cuy_asiento_a_op(p_mov text, p_anterior text)
returns integer language plpgsql security definer set search_path = public as $$
declare v_num text; r record; n integer := 0;
begin
  select nullif(btrim(asiento_num), '') into v_num from public.adminfin_cuy_movimientos where id = p_mov;
  if v_num is null then return 0; end if;
  for r in
    select distinct s.compras_pago_id as pid
      from public.adminfin_cuy_aplicaciones a
      join public.compras_solicitudes_pago s on s.cuy_comprobante_id = a.comprobante_id
     where a.movimiento_id = p_mov and s.compras_pago_id is not null
  loop
    begin
      -- el literal toma el tipo de la columna (texto o número); solo si está vacía o tenía el N° anterior de este movimiento
      execute format(
        'update public.compras_pagos set asiento_num = %L
          where id = %s and (nullif(btrim(asiento_num::text), '''') is null or asiento_num::text = %L)',
        v_num, r.pid, coalesce(nullif(btrim(p_anterior), ''), v_num));
      n := n + 1;
    exception when others then
      raise notice 'No se pudo copiar el asiento % a la OP %: %', v_num, r.pid, sqlerrm;
    end;
  end loop;
  return n;
end $$;

create or replace function public.cuy_mov_asiento_op_trg()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if nullif(btrim(coalesce(new.asiento_num, '')), '') is not null
     and (tg_op = 'INSERT' or new.asiento_num is distinct from old.asiento_num) then
    perform public.cuy_asiento_a_op(new.id, case when tg_op = 'UPDATE' then old.asiento_num end);
  end if;
  return null;
end $$;

create or replace function public.cuy_apl_asiento_op_trg()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.cuy_asiento_a_op(new.movimiento_id, null);
  return null;
end $$;

drop trigger if exists cuy_mov_asiento_op on public.adminfin_cuy_movimientos;
create trigger cuy_mov_asiento_op after insert or update of asiento_num on public.adminfin_cuy_movimientos
  for each row execute function public.cuy_mov_asiento_op_trg();

drop trigger if exists cuy_apl_asiento_op on public.adminfin_cuy_aplicaciones;
create trigger cuy_apl_asiento_op after insert on public.adminfin_cuy_aplicaciones
  for each row execute function public.cuy_apl_asiento_op_trg();

-- Retroactivo: movimientos que ya tienen N° de asiento
select count(*) as ops_actualizadas
  from (select public.cuy_asiento_a_op(m.id, null) from public.adminfin_cuy_movimientos m
         where nullif(btrim(coalesce(m.asiento_num, '')), '') is not null) t;

commit;

-- Verificación: las OP de Uruguay con su asiento (las que ya tenían N° en Contabilidad UY deberían mostrarlo)
select p.id as pago_id, p.asiento_num, s.nro_factura, s.estado
  from public.compras_solicitudes_pago s join public.compras_pagos p on p.id = s.compras_pago_id
 where s.tipo = 'transferencia_uy' order by p.id desc limit 20;

-- Tareas → Proveedores: tilde de «Registrada» / «Pagada» desde el Informe OC de Tango
-- (el que se sube en Compras ↔ Finanzas → tabla compras_oc_informe).
--
-- Agrega a la plantilla (adminfin_tareas_fijas) tres datos por proveedor:
--   · tango_proveedor : código del proveedor en Tango (ej. OSDIPP, SWISSM, EDESUR).
--   · tango_oc        : opcional. N° de OC separados por coma (ej. "62" o "74"), para cuando un mismo
--                       proveedor tiene más de una tarea (OSDE Gerencia / Administración, EDESUR planta / oficina).
--   · tango_desfase   : qué renglón de la OC abierta corresponde a la tarea, por su «plan de entrega»:
--                       0 = mismo mes que el de la tarea; 1 = mes siguiente; -1 = mes anterior.
--
-- No cambia permisos: la plantilla la sigue editando solo supervisión (políticas existentes) y el
-- Informe OC ya lo puede leer el sector adminfin (sql/2026-10_solpago_carga_adminfin.sql).
-- Los códigos NO se cargan acá (el repo es público): se completan en la app, Tareas fijas → Editar.
--
-- Deshacer:
--   alter table public.adminfin_tareas_fijas drop column if exists tango_proveedor,
--     drop column if exists tango_oc, drop column if exists tango_desfase;

alter table public.adminfin_tareas_fijas add column if not exists tango_proveedor text;
alter table public.adminfin_tareas_fijas add column if not exists tango_oc text;
alter table public.adminfin_tareas_fijas add column if not exists tango_desfase smallint not null default 0;

do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'adminfin_tareas_fijas_tango_desfase_chk') then
    alter table public.adminfin_tareas_fijas add constraint adminfin_tareas_fijas_tango_desfase_chk check (tango_desfase between -2 and 2);
  end if;
end $$;

-- Verificación: tienen que aparecer las 3 columnas
select column_name, data_type, column_default from information_schema.columns
 where table_schema = 'public' and table_name = 'adminfin_tareas_fijas' and column_name like 'tango_%' order by column_name;

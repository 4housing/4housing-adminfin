-- Corrige el TC (UYU por USD) de dos facturas de OG de noviembre al criterio general: BCU (DLS. USA BILLETE) del día hábil anterior.
--   A 406227 · OG 2153 · fecha 24/11/2026 → BCU 23/11/2026 = 40,721   (tenía 40,191)
--   A 219    · OG 2170 · fecha 30/11/2026 → BCU 27/11/2026 = 40,613   (tenía 40,784)
-- Solo cambia la fila si todavía tiene el TC anterior (no pisa un valor que alguien haya vuelto a tocar).
-- Correr en el SQL Editor de Supabase; no hace falta publicar nada para que tenga efecto.
begin;

update public.adminfin_contabilidad_uy
   set tc = 40.721,
       observaciones = coalesce(nullif(observaciones,'') || ' · ', '') || 'TC corregido a BCU del 23/11/2026 (día hábil anterior); tenía 40,191'
 where serie_numero = 'A 406227' and concepto like 'OG 2153%' and tc = 40.191;

update public.adminfin_contabilidad_uy
   set tc = 40.613,
       observaciones = coalesce(nullif(observaciones,'') || ' · ', '') || 'TC corregido a BCU del 27/11/2026 (día hábil anterior); tenía 40,784'
 where serie_numero = 'A 219' and concepto like 'OG 2170%' and tc = 40.784;

commit;

-- Verificación: tienen que salir 2 filas con el TC nuevo
select id, fecha, serie_numero, concepto, total_usd, tc, observaciones
from public.adminfin_contabilidad_uy
where (serie_numero = 'A 406227' and concepto like 'OG 2153%') or (serie_numero = 'A 219' and concepto like 'OG 2170%');

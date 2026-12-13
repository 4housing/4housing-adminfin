-- Diagnóstico: por qué Contabilidad UY dice «no está en el diccionario» para 55000018 (y revisar 11600003 / 11520002).
-- Correr A MANO en el SQL Editor de Supabase. El PASO 1 solo lee. El PASO 2 está comentado: se corre solo si el paso 1 muestra confidencial = true
-- y vos decidís que esa cuenta puede verse desde Administración y Finanzas.
--
-- Por qué puede pasar: la lectura del diccionario desde adminfin (sql/2026-10_contabilidad_uy_diccionario.sql) NO muestra las cuentas
-- marcadas confidenciales en Compras. Si 55000018 existe pero está marcada, adminfin no la ve. Si la fila no existe, hay que importarla en Compras.

-- PASO 1 (solo lectura): ¿existen y cómo están marcadas?
select cod, descripcion, habil, usa_aux, confidencial
  from public.compras_cuentas_contables
 where cod in ('55000018', '11600003', '11520002', '11510001', '54000015')
 order by cod;

-- PASO 2 (solo si confidencial = true y querés que se vea): sacar la marca de confidencial.
-- begin;
-- update public.compras_cuentas_contables set confidencial = false where cod = '55000018';
-- commit;

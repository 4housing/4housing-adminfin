// =====================================================================
// 4housing — Edge Function: flujo-bancos
// Lee de SharePoint las conciliaciones bancarias (Excel) de
//   Gerencia de Administración y Finanzas / 04 GERENCIA ADMINISTRACION Y FINANZAS /
//   Contabilidad / 03. BANCOS   ("N- Banco - NOMBRE - AAAA-AAAA.xlsx")
// para el Flujo de fondos de la app de Administración. Solo LEE.
//   GET ?accion=lista          → los Excel de bancos (id, nombre, tamaño, modificado, por)
//   GET ?accion=archivo&id=…   → el contenido del Excel (la app lo lee en el navegador)
// Acceso: usuario logueado con permiso 'flujo' en Administración (adminfin_puede_ver), o
// pg_cron con x-avisos-token (solo la lista). Microsoft Graph con credenciales de la
// aplicación (los mismos secrets GRAPH_* que los avisos de cobranza).
// =====================================================================
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const URL_SB = Deno.env.get("SUPABASE_URL")!, ANON = Deno.env.get("SUPABASE_ANON_KEY")!, SRV = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const G = { tenant: Deno.env.get("GRAPH_TENANT_ID"), id: Deno.env.get("GRAPH_CLIENT_ID"), secret: Deno.env.get("GRAPH_CLIENT_SECRET") };
const DRIVE = "b!nOCeHywKNkKDlDq7SgcNHStEAo-QO2hIj7JeWoFmZDk_U0HkW7JtQaIerokuYqIw";   // Documentos compartidos · Gerencia de Administración y Finanzas
const CARPETA = "04 GERENCIA ADMINISTRACION Y FINANZAS/Contabilidad/03. BANCOS";
const ES_BANCO = /^\d+\s*-\s*Banco\s*-\s*.+\.xlsx$/i;
const CORS = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-avisos-token", "Access-Control-Allow-Methods": "GET, OPTIONS" };
const json = (o: unknown, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { ...CORS, "Content-Type": "application/json" } });

let _tok: { t: string; exp: number } | null = null;
async function graphToken() {
  if (_tok && _tok.exp > Date.now() + 60000) return _tok.t;
  const r = await fetch(`https://login.microsoftonline.com/${G.tenant}/oauth2/v2.0/token`, { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ client_id: G.id!, client_secret: G.secret!, scope: "https://graph.microsoft.com/.default", grant_type: "client_credentials" }) });
  const j = await r.json(); if (!r.ok) throw new Error("token Graph " + r.status + " " + (j.error_description || j.error || ""));
  _tok = { t: j.access_token, exp: Date.now() + (j.expires_in || 3000) * 1000 }; return _tok.t;
}
const enc = (p: string) => p.split("/").map(encodeURIComponent).join("/");
async function lista() {
  const r = await fetch(`https://graph.microsoft.com/v1.0/drives/${DRIVE}/root:/${enc(CARPETA)}:/children?$top=200&$select=id,name,size,lastModifiedDateTime,lastModifiedBy,file`,
    { headers: { Authorization: "Bearer " + await graphToken() } });
  const j = await r.json(); if (!r.ok) throw new Error("SharePoint " + r.status + ": " + (j.error?.message || ""));
  return (j.value || []).filter((x: any) => x.file && ES_BANCO.test(x.name))
    .map((x: any) => ({ id: x.id, nombre: x.name, tamano: x.size, modificado: x.lastModifiedDateTime, por: x.lastModifiedBy?.user?.displayName || "" }))
    .sort((a: any, b: any) => parseInt(a.nombre) - parseInt(b.nombre) || a.nombre.localeCompare(b.nombre));
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  const u = new URL(req.url), accion = u.searchParams.get("accion") || "lista";
  try {
    // Quién llama
    let autorizado = false;
    const tokAv = req.headers.get("x-avisos-token");
    if (tokAv && accion === "lista") {
      const adm = createClient(URL_SB, SRV, { auth: { persistSession: false } });
      const { data } = await adm.rpc("cobro_avisos_token_ok", { p: tokAv }); autorizado = data === true;
    } else {
      const auth = req.headers.get("Authorization") || "";
      if (auth.startsWith("Bearer ")) {
        const sb = createClient(URL_SB, ANON, { global: { headers: { Authorization: auth } }, auth: { persistSession: false } });
        const { data: usr } = await sb.auth.getUser(auth.slice(7));
        if (usr?.user) { const { data } = await sb.rpc("adminfin_puede_ver", { p_sec: "flujo" }); autorizado = data === true; }
      }
    }
    if (!autorizado) return json({ error: "No tenés permiso para el Flujo de fondos (Administración → flujo)." }, 403);

    if (accion === "lista") return json({ archivos: await lista() });
    if (accion === "archivo") {
      const id = u.searchParams.get("id") || "";
      if (!/^[A-Z0-9]{20,60}$/.test(id)) return json({ error: "id inválido" }, 400);
      // solo archivos de la carpeta de bancos
      if (!(await lista()).some((x: any) => x.id === id)) return json({ error: "Ese archivo no es una conciliación de 03. BANCOS" }, 403);
      const r = await fetch(`https://graph.microsoft.com/v1.0/drives/${DRIVE}/items/${id}/content`, { headers: { Authorization: "Bearer " + await graphToken() } });
      if (!r.ok) return json({ error: "SharePoint " + r.status }, 502);
      return new Response(r.body, { headers: { ...CORS, "Content-Type": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" } });
    }
    return json({ error: "acción desconocida" }, 400);
  } catch (e) { return json({ error: String((e as Error).message || e) }, 500); }
});

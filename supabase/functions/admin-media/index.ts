import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2.119.2";

const headers = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
  "Cache-Control": "no-store",
};
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers });
  if (req.method !== "POST") return reply({ error: "method" }, 405);
  const token = req.headers.get("Authorization")?.match(/^Bearer (.+)$/i)?.[1];
  if (!token) return reply({ error: "unauthorized" }, 401);
  try {
    const url = Deno.env.get("SUPABASE_URL")!;
    const user = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, {
      global: { headers: { Authorization: "Bearer " + token } }, auth: { persistSession: false },
    });
    const { data: auth, error: authError } = await user.auth.getUser(token);
    if (authError || !auth.user) return reply({ error: "unauthorized" }, 401);
    const input = await req.json();
    if (!input || !["preview", "remove"].includes(input.action) ||
      typeof input.reporter !== "string" || typeof input.reported !== "string" ||
      !Number.isSafeInteger(input.message) || input.message < 1) return reply({ error: "invalid" }, 400);
    const args = { p_reporter: input.reporter, p_reported: input.reported, p_message: input.message };
    const { data, error } = await user.rpc("admin_media_info", args);
    if (error || !data?.length) return reply({ error: "not_available" }, 403);
    const path = data[0].media_path;
    const service = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
    if (input.action === "preview") {
      const signed = await service.storage.from("media").createSignedUrl(path, 120);
      if (signed.error || !signed.data?.signedUrl) return reply({ error: "preview_failed" }, 500);
      return reply({ url: signed.data.signedUrl, kind: data[0].kind });
    }
    const removed = await service.storage.from("media").remove([path]);
    if (removed.error) return reply({ error: "remove_failed" }, 500);
    const finish = await service.rpc("admin_finish_media_removal", { ...args, p_admin: auth.user.id, p_path: path });
    if (finish.error || !finish.data) return reply({ error: "update_failed" }, 500);
    return reply({ ok: true });
  } catch {
    return reply({ error: "request_failed" }, 400);
  }
});

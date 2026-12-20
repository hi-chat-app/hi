import { createClient } from "npm:@supabase/supabase-js@2.119.2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (status: number, body: object) => new Response(JSON.stringify(body), {
  status, headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" },
});

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return reply(405, { ok: false });
  const token = req.headers.get("Authorization")?.match(/^Bearer ([^ ]+)$/i)?.[1];
  if (!token) return reply(401, { ok: false });
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key) return reply(500, { ok: false });
  const admin = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
  try {
    const { data: { user }, error: authError } = await admin.auth.getUser(token);
    if (authError || !user) return reply(401, { ok: false });
    // The caller can only delete the account identified by their verified token.
    for (const bucket of ["avatars", "media"]) {
      let complete = false;
      for (let batch = 0; batch < 100; batch++) {
        const { data: files, error } = await admin.storage.from(bucket).list(user.id, { limit: 100, offset: 0 });
        if (error) throw error;
        if (!files?.length) { complete = true; break; }
        if (files.some(f => !f.id || !f.name || f.name.includes("/") || f.name === "." || f.name === "..")) {
          throw new Error("Unexpected storage path");
        }
        const { error: removeError } = await admin.storage.from(bucket).remove(files.map(f => user.id + "/" + f.name));
        if (removeError) throw removeError;
      }
      if (!complete) throw new Error("Storage cleanup incomplete");
    }
    const { error: inquiryError } = await admin.from("inquiries").delete().eq("from_id", user.id);
    if (inquiryError) throw inquiryError;
    // Foreign keys cascade from auth.users to the profile and its related rows.
    const { error: deleteError } = await admin.auth.admin.deleteUser(user.id);
    if (deleteError) throw deleteError;
    return reply(200, { ok: true });
  } catch {
    return reply(500, { ok: false });
  }
});

// hi! 自動削除：7日たった写真・動画・声と、使われていない古いファイルを消す。
// 毎日1回、データベースの予約（pg_cron）から呼ばれる。何度呼ばれても、消す対象は同じ条件なので安全。
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2.119.2";

const DAYS = 7;

Deno.serve(async () => {
  const url = Deno.env.get("SUPABASE_URL")!;
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const sb = createClient(url, key, { auth: { persistSession: false } });

  let removed = 0, marked = 0;
  for (let round = 0; round < 10; round++) {
    const { data, error } = await sb.rpc("media_to_expire", { p_days: DAYS, p_limit: 500 });
    if (error) return json({ ok: false, step: "list", error: error.message, removed, marked }, 500);
    const paths = (data ?? []).map((r: { name: string }) => r.name);
    if (!paths.length) break;
    for (let i = 0; i < paths.length; i += 100) {
      const chunk = paths.slice(i, i + 100);
      const rm = await sb.storage.from("media").remove(chunk);
      if (rm.error) return json({ ok: false, step: "remove", error: rm.error.message, removed, marked }, 500);
      removed += rm.data?.length ?? 0;
      const mk = await sb.rpc("mark_media_expired", { p_paths: chunk });
      if (mk.error) return json({ ok: false, step: "mark", error: mk.error.message, removed, marked }, 500);
      marked += mk.data ?? 0;
    }
    if (paths.length < 500) break;
  }
  return json({ ok: true, removed, marked });
});

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

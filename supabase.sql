-- =========================================================
-- hi! 本番用データベース（Supabase の「SQL Editor」に貼って Run）
-- 何度実行しても大丈夫なように書いています。
-- =========================================================

-- ---------- プロフィール ----------
create table if not exists public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  name       text not null check (char_length(name) between 1 and 12),
  color      text not null default '#176d55' check (color ~ '^#[0-9a-f]{6}$'),
  gender     text not null default '答えない' check (gender in ('男性', '女性', 'その他', '答えない')),
  country    text check (country is null or char_length(country) <= 20),
  langs      text[] not null default '{}' check (cardinality(langs) between 1 and 8),
  ways       text[] not null default '{}' check (cardinality(ways) <= 6),
  likes      text[] not null default '{}' check (cardinality(likes) <= 5),
  bio        text not null default '' check (char_length(bio) <= 40),
  last_seen  timestamptz not null default now(),
  suspended  boolean not null default false,   -- 通報が重なると自動で true（本人は変更できない）
  created_at timestamptz not null default now()
);
create index if not exists profiles_last_seen on public.profiles (last_seen desc);

-- すでに古い版を実行していた場合のための追加
alter table public.profiles add column if not exists ways text[] not null default '{}';

-- ---------- メッセージ ----------
create table if not exists public.messages (
  id         bigint generated always as identity primary key,
  from_id    uuid not null references public.profiles(id) on delete cascade,
  to_id      uuid not null references public.profiles(id) on delete cascade,
  body       text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now(),
  check (from_id <> to_id)
);
-- 写真・動画・声（kind）。中身はストレージに置き、ここには場所と大きさだけ
alter table public.messages add column if not exists kind text not null default 'text';
alter table public.messages add column if not exists media_path text;
alter table public.messages add column if not exists media_size int;
do $$ begin
  alter table public.messages add constraint messages_kind check (kind in ('text', 'photo', 'video', 'voice'));
exception when duplicate_object then null; end $$;
create index if not exists messages_pair on public.messages (from_id, to_id, created_at desc);
create index if not exists messages_to on public.messages (to_id, created_at desc);

-- ---------- ♡（また話したい）・ブロック・通報 ----------
create table if not exists public.hearts (
  from_id uuid not null references public.profiles(id) on delete cascade,
  to_id   uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (from_id, to_id)
);
create table if not exists public.blocks (
  blocker uuid not null references public.profiles(id) on delete cascade,
  blocked uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker, blocked)
);
create table if not exists public.reports (
  id         bigint generated always as identity primary key,
  reporter   uuid not null references public.profiles(id) on delete cascade,
  reported   uuid not null references public.profiles(id) on delete cascade,
  reason     text not null default '' check (char_length(reason) <= 200),
  created_at timestamptz not null default now(),
  unique (reporter, reported)
);

-- ---------- 補助の関数 ----------
-- 内部用の関数は、外（API）から直接呼べない private に置く
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

create or replace function private.is_blocked_between(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = public, private as $$
  select exists (select 1 from blocks where (blocker = a and blocked = b) or (blocker = b and blocked = a));
$$;

create or replace function private.is_suspended(u uuid) returns boolean
language sql stable security definer set search_path = public, private as $$
  select coalesce((select suspended from profiles where id = u), false);
$$;

create or replace function public.is_friend(other uuid) returns boolean
language sql stable security definer set search_path = public, private as $$
  select exists (select 1 from hearts where from_id = auth.uid() and to_id = other)
     and exists (select 1 from hearts where from_id = other and to_id = auth.uid())
     and not is_blocked_between(auth.uid(), other);
$$;

-- ♡を押す／取り消す。相手の♡があるかどうかは、お互いがそろったときだけ分かる
create or replace function public.toggle_heart(other uuid) returns json
language plpgsql security definer set search_path = public, private as $$
declare mine boolean;
begin
  if other = auth.uid() or is_blocked_between(auth.uid(), other) then
    return json_build_object('mine', false, 'mutual', false);
  end if;
  if is_friend(other) then  -- 友達になった後は取り消さない（解除はブロックで）
    return json_build_object('mine', true, 'mutual', true);
  end if;
  if exists (select 1 from hearts where from_id = auth.uid() and to_id = other) then
    delete from hearts where from_id = auth.uid() and to_id = other; mine := false;
  else
    insert into hearts (from_id, to_id) values (auth.uid(), other); mine := true;
  end if;
  return json_build_object('mine', mine, 'mutual', is_friend(other));
end $$;

-- 友達一覧（お互い♡を押した人）
alter table public.profiles add column if not exists avatar text
  check (avatar is null or (avatar ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(webp|jpg)$' and split_part(avatar, '/', 1) = id::text));
drop function if exists public.my_friends();
create function public.my_friends()
returns table (id uuid, name text, color text, country text, gender text, langs text[], likes text[], bio text, avatar text)
language sql stable security definer set search_path = public, private as $$
  select p.id, p.name, p.color, p.country, p.gender, p.langs, p.likes, p.bio, case when p.suspended then null else p.avatar end
  from profiles p
  where exists (select 1 from hearts where from_id = auth.uid() and to_id = p.id)
    and exists (select 1 from hearts where from_id = p.id and to_id = auth.uid())
    and not is_blocked_between(auth.uid(), p.id)
  order by p.last_seen desc;
$$;

-- いま話せる人（5分以内に開いていた人）。ブロック関係・停止中の人は出さない。20人ずつ
drop function if exists public.people_online(text, text, int, int);
create function public.people_online(p_country text default null, p_gender text default null, p_offset int default 0, p_limit int default 20)
returns table (id uuid, name text, color text, country text, gender text, langs text[], likes text[], bio text, friend boolean, avatar text)
language sql stable security definer set search_path = public, private as $$
  select p.id, p.name, p.color, p.country, p.gender, p.langs, p.likes, p.bio, is_friend(p.id), p.avatar
  from profiles p
  where p.last_seen > now() - interval '5 minutes'
    and p.id <> auth.uid()
    and not p.suspended
    and not is_blocked_between(auth.uid(), p.id)
    and (p_country is null or p.country = p_country)
    and (p_gender is null or p.gender = p_gender)
  order by p.last_seen desc, p.id
  offset greatest(p_offset, 0) limit least(greatest(p_limit, 1), 50);
$$;

-- 送りすぎ防止：1分に20通まで
create or replace function private.check_message_rate() returns trigger
language plpgsql security definer set search_path = public, private as $$
begin
  if (select count(*) from messages where from_id = new.from_id and created_at > now() - interval '1 minute') >= 20 then
    raise exception 'rate_limited';
  end if;
  return new;
end $$;
drop trigger if exists messages_rate on public.messages;
create trigger messages_rate before insert on public.messages for each row execute function private.check_message_rate();

-- 通報が3人から集まったら、自動で一時停止（週末に確認して解除・追放を決める）
create or replace function private.auto_suspend() returns trigger
language plpgsql security definer set search_path = public, private as $$
begin
  if (select count(distinct reporter) from reports where reported = new.reported) >= 3 then
    update profiles set suspended = true where id = new.reported;
  end if;
  return new;
end $$;
drop trigger if exists reports_auto_suspend on public.reports;
create trigger reports_auto_suspend after insert on public.reports for each row execute function private.auto_suspend();

-- ---------- 見せてよい範囲（RLS） ----------
alter table public.profiles enable row level security;
alter table public.messages enable row level security;
alter table public.hearts   enable row level security;
alter table public.blocks   enable row level security;
alter table public.reports  enable row level security;

drop policy if exists "profiles: read"       on public.profiles;
drop policy if exists "profiles: insert own" on public.profiles;
drop policy if exists "profiles: update own" on public.profiles;
drop policy if exists "profiles: delete own" on public.profiles;
create policy "profiles: read"       on public.profiles for select to authenticated using (true);
create policy "profiles: insert own" on public.profiles for insert to authenticated with check (id = auth.uid());
create policy "profiles: update own" on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());
create policy "profiles: delete own" on public.profiles for delete to authenticated using (id = auth.uid());
-- 本人が「停止中」を書きかえられないよう、書ける列を限定
revoke insert, update on public.profiles from authenticated, anon;
grant insert (id, name, color, gender, country, langs, ways, likes, bio, last_seen) on public.profiles to authenticated;
grant update (name, color, gender, country, langs, ways, likes, bio, last_seen) on public.profiles to authenticated;

drop policy if exists "messages: read own"   on public.messages;
drop policy if exists "messages: send"       on public.messages;
drop policy if exists "messages: delete own" on public.messages;
create policy "messages: read own" on public.messages for select to authenticated
  using (auth.uid() in (from_id, to_id));
-- 文字はだれにでも。写真・動画・声は「友達だけ」（知らない人から突然画像が届かないように）
create policy "messages: send" on public.messages for insert to authenticated
  with check (
    from_id = auth.uid() and not private.is_blocked_between(from_id, to_id) and not private.is_suspended(auth.uid())
    and (
      (kind = 'text' and media_path is null)
      or (kind in ('photo', 'video', 'voice') and is_friend(to_id) and media_path like auth.uid()::text || '/%' and media_size <= 1048576)
    )
  );
create policy "messages: delete own" on public.messages for delete to authenticated using (from_id = auth.uid());

drop policy if exists "hearts: own" on public.hearts;
create policy "hearts: own" on public.hearts for select to authenticated using (from_id = auth.uid());

drop policy if exists "blocks: read own"   on public.blocks;
drop policy if exists "blocks: add own"    on public.blocks;
drop policy if exists "blocks: remove own" on public.blocks;
create policy "blocks: read own"   on public.blocks for select to authenticated using (blocker = auth.uid());
create policy "blocks: add own"    on public.blocks for insert to authenticated with check (blocker = auth.uid());
create policy "blocks: remove own" on public.blocks for delete to authenticated using (blocker = auth.uid());

drop policy if exists "reports: add own" on public.reports;
create policy "reports: add own" on public.reports for insert to authenticated with check (reporter = auth.uid());

-- 関数は、ログインした人だけが呼べる
revoke execute on function private.is_blocked_between(uuid, uuid), private.is_suspended(uuid), private.check_message_rate(), private.auto_suspend() from public, anon, authenticated;
grant  execute on function private.is_blocked_between(uuid, uuid), private.is_suspended(uuid) to authenticated;
revoke execute on function public.toggle_heart(uuid), public.my_friends(), public.people_online(text, text, int, int), public.is_friend(uuid) from public, anon;
grant  execute on function public.toggle_heart(uuid), public.my_friends(), public.people_online(text, text, int, int), public.is_friend(uuid) to authenticated;

-- ---------- 写真・動画・声の置き場所（Storage） ----------
-- 1つ1MBまで。決まった種類のファイルだけ。外から直接は見えない（public = false）
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('media', 'media', false, 1048576, array['image/webp', 'image/jpeg', 'video/webm', 'video/mp4', 'video/quicktime', 'audio/webm', 'audio/mp4', 'audio/mpeg', 'audio/x-m4a', 'audio/aac'])
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "media: upload own" on storage.objects;
drop policy if exists "media: read"       on storage.objects;
drop policy if exists "media: delete own" on storage.objects;
-- 自分のフォルダ（自分のID）にだけ置ける
create policy "media: upload own" on storage.objects for insert to authenticated
  with check (bucket_id = 'media' and (storage.foldername(name))[1] = auth.uid()::text);
-- 見られるのは、送った本人と、そのメッセージを受け取った人だけ
create policy "media: read" on storage.objects for select to authenticated
  using (bucket_id = 'media' and (
    (storage.foldername(name))[1] = auth.uid()::text
    or exists (select 1 from public.messages m where m.media_path = storage.objects.name and auth.uid() in (m.from_id, m.to_id))
  ));
create policy "media: delete own" on storage.objects for delete to authenticated
  using (bucket_id = 'media' and (storage.foldername(name))[1] = auth.uid()::text);

-- ---------- 届いたメッセージをすぐ知らせる（Realtime） ----------
do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'messages') then
    alter publication supabase_realtime add table public.messages;
  end if;
end $$;


-- ---------- 3日たった写真・動画・声を自動で消す ----------
-- 対象を探す（3日たったもの＋どのメッセージにも使われていない1日以上前のファイル）
create or replace function public.media_to_expire(p_days int default 3, p_limit int default 500)
returns table (name text)
language sql stable security definer set search_path = public, storage as $$
  select o.name
  from storage.objects o
  where o.bucket_id = 'media'
    and (
      o.created_at < now() - make_interval(days => p_days)
      or (o.created_at < now() - interval '1 day'
          and not exists (select 1 from public.messages m where m.media_path = o.name))
    )
  order by o.created_at
  limit least(greatest(p_limit, 1), 1000);
$$;
-- 消したあと、会話の中の表示を「消えました」に変える
create or replace function public.mark_media_expired(p_paths text[])
returns int
language sql security definer set search_path = public as $$
  with u as (
    update public.messages
       set body = case kind when 'photo' then '📷 写真' when 'video' then '🎬 動画' when 'voice' then '🎙 声' else body end || '（3日たったので消えました）',
           media_path = null
     where media_path = any(p_paths)
    returning 1
  )
  select count(*)::int from u;
$$;
revoke execute on function public.media_to_expire(int, int), public.mark_media_expired(text[]) from public, anon, authenticated;
grant execute on function public.media_to_expire(int, int), public.mark_media_expired(text[]) to service_role;

-- 毎日 日本時間 3:17 に、Edge Function「expire-media」（supabase/functions/expire-media/index.ts）を呼ぶ
-- ※ YOUR-ANON-JWT は Project Settings → API Keys の「Legacy anon key」（eyJ… で始まるもの）
create extension if not exists pg_cron;
create extension if not exists pg_net;
-- select cron.schedule('hi-expire-media', '17 18 * * *', $cron$
--   select net.http_post(
--     url := 'https://YOUR-PROJECT.supabase.co/functions/v1/expire-media',
--     headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer YOUR-ANON-JWT'),
--     body := '{}'::jsonb, timeout_milliseconds := 60000);
-- $cron$);

-- ---- メッセージの取り消し（自分が送ったものだけ。相手の画面からも消える） ----
alter table public.messages add column if not exists unsent boolean not null default false;
create or replace function public.unsend_message(p_id bigint)
returns json
language plpgsql security definer set search_path = public, private as $$
declare old_path text;
begin
  select media_path into old_path from messages where id = p_id and from_id = auth.uid() and not unsent;
  if not found then return json_build_object('ok', false); end if;
  update messages
     set body = '（取り消されました）', kind = 'text', media_path = null, media_size = null, unsent = true
   where id = p_id and from_id = auth.uid();
  return json_build_object('ok', true, 'media_path', old_path);
end $$;
revoke execute on function public.unsend_message(bigint) from public, anon;
grant execute on function public.unsend_message(bigint) to authenticated;

-- ---- プロフィール写真（相手にも見える。256pxの小さい画像だけ） ----
alter table public.profiles add column if not exists avatar text
  check (avatar is null or (avatar ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}\.(webp|jpg)$' and split_part(avatar, '/', 1) = id::text));
grant insert (avatar) on public.profiles to authenticated;
grant update (avatar) on public.profiles to authenticated;
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 60000, array['image/webp', 'image/jpeg'])
on conflict (id) do update set public = true, file_size_limit = 60000, allowed_mime_types = array['image/webp', 'image/jpeg'];
drop policy if exists "avatars upload own" on storage.objects;
drop policy if exists "avatars delete own" on storage.objects;
create policy "avatars upload own" on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text and not private.is_suspended(auth.uid()));
create policy "avatars delete own" on storage.objects for delete to authenticated
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);

-- ---- アプリ内のお問い合わせ（運営だけが読める。1日5件まで） ----
create table if not exists public.inquiries (
  id         bigint generated always as identity primary key,
  from_id    uuid references public.profiles(id) on delete set null,
  body       text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now()
);
alter table public.inquiries enable row level security;
create or replace function private.inquiry_ok(uid uuid) returns boolean
language sql stable security definer set search_path = public, private as $$
  select (select count(*) from public.inquiries where from_id = uid and created_at > now() - interval '1 day') < 5;
$$;
revoke all on function private.inquiry_ok(uuid) from public, anon;
grant execute on function private.inquiry_ok(uuid) to authenticated;
drop policy if exists "inquiries: send own" on public.inquiries;
create policy "inquiries: send own" on public.inquiries for insert to authenticated
  with check (from_id = auth.uid() and private.inquiry_ok(auth.uid()));
revoke all on public.inquiries from anon, authenticated;
grant insert (from_id, body) on public.inquiries to authenticated;
-- 運営が読むとき（SQL Editor で）： select * from public.inquiries order by id desc;

-- ---- 運営（管理画面） ----
create table if not exists public.admins (user_id uuid primary key references public.profiles(id) on delete cascade);
alter table public.admins enable row level security;
revoke all on public.admins from anon, authenticated;
alter table public.reports add column if not exists handled boolean not null default false;
create or replace function private.is_admin(u uuid) returns boolean
language sql stable security definer set search_path = public, private as $$
  select exists (select 1 from public.admins where user_id = u);
$$;
revoke all on function private.is_admin(uuid) from public, anon;
grant execute on function private.is_admin(uuid) to authenticated;
create or replace function private.auto_suspend() returns trigger
language plpgsql security definer set search_path = public, private as $$
begin
  if (select count(distinct reporter) from reports where reported = new.reported and not handled) >= 3 then
    update profiles set suspended = true where id = new.reported;
  end if;
  return new;
end $$;
create or replace function public.am_i_admin() returns boolean
language sql stable security definer set search_path = public, private as $$ select private.is_admin(auth.uid()); $$;
create or replace function public.admin_reports()
returns table (id uuid, name text, color text, avatar text, bio text, gender text, suspended boolean,
               open_count int, total_count int, reasons text[], last_at timestamptz)
language plpgsql stable security definer set search_path = public, private as $$
begin
  if not private.is_admin(auth.uid()) then raise exception 'not admin'; end if;
  return query
  select p.id, p.name, p.color, p.avatar, p.bio, p.gender, p.suspended,
         (count(*) filter (where not r.handled))::int, count(*)::int, array_agg(distinct r.reason), max(r.created_at)
  from reports r join profiles p on p.id = r.reported group by p.id
  order by (count(*) filter (where not r.handled) > 0) desc, max(r.created_at) desc limit 100;
end $$;
create or replace function public.admin_report_detail(p_user uuid)
returns table (report_id bigint, reporter uuid, reporter_name text, reason text, handled boolean, created_at timestamptz)
language plpgsql stable security definer set search_path = public, private as $$
begin
  if not private.is_admin(auth.uid()) then raise exception 'not admin'; end if;
  return query select r.id, r.reporter, coalesce(p.name, '（退会）'), r.reason, r.handled, r.created_at
  from reports r left join profiles p on p.id = r.reporter where r.reported = p_user order by r.created_at desc;
end $$;
-- 通報があった2人のやりとりだけを見る（プライバシーポリシー第6条）
create or replace function public.admin_conversation(p_reporter uuid, p_reported uuid)
returns table (id bigint, from_id uuid, body text, kind text, unsent boolean, created_at timestamptz)
language plpgsql stable security definer set search_path = public, private as $$
begin
  if not private.is_admin(auth.uid()) then raise exception 'not admin'; end if;
  if not exists (select 1 from reports where reporter = p_reporter and reported = p_reported) then
    raise exception 'no report between these users';
  end if;
  return query select * from (
    select m.id, m.from_id, m.body, m.kind, m.unsent, m.created_at from messages m
    where (m.from_id = p_reporter and m.to_id = p_reported) or (m.from_id = p_reported and m.to_id = p_reporter)
    order by m.id desc limit 200) t order by t.id;
end $$;
create or replace function public.admin_set_suspended(p_user uuid, p_suspended boolean)
returns void language plpgsql security definer set search_path = public, private as $$
begin
  if not private.is_admin(auth.uid()) then raise exception 'not admin'; end if;
  update profiles set suspended = p_suspended where id = p_user;
  update reports set handled = true where reported = p_user;
end $$;
create or replace function public.admin_mark_handled(p_user uuid)
returns void language plpgsql security definer set search_path = public, private as $$
begin
  if not private.is_admin(auth.uid()) then raise exception 'not admin'; end if;
  update reports set handled = true where reported = p_user;
end $$;
create or replace function public.admin_clear_profile(p_user uuid)
returns text language plpgsql security definer set search_path = public, private as $$
declare old text;
begin
  if not private.is_admin(auth.uid()) then raise exception 'not admin'; end if;
  select avatar into old from profiles where id = p_user;
  update profiles set avatar = null, bio = '' where id = p_user;
  return old;
end $$;
create or replace function public.admin_inquiries()
returns table (id bigint, from_name text, body text, created_at timestamptz)
language plpgsql stable security definer set search_path = public, private as $$
begin
  if not private.is_admin(auth.uid()) then raise exception 'not admin'; end if;
  return query select i.id, coalesce(p.name, '（退会）'), i.body, i.created_at
  from inquiries i left join profiles p on p.id = i.from_id order by i.id desc limit 100;
end $$;
drop policy if exists "avatars delete admin" on storage.objects;
create policy "avatars delete admin" on storage.objects for delete to authenticated
  using (bucket_id = 'avatars' and private.is_admin(auth.uid()));
do $$ declare f text; begin
  foreach f in array array['am_i_admin()','admin_reports()','admin_report_detail(uuid)','admin_conversation(uuid, uuid)',
    'admin_set_suspended(uuid, boolean)','admin_mark_handled(uuid)','admin_clear_profile(uuid)','admin_inquiries()'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;
-- 運営アカウントの追加： insert into public.admins (user_id) values ('<プロフィールのID>');

-- ---- 運営以外は、運営・公式とまぎらわしい名前を使えない ----
create or replace function private.reserved_name(n text) returns boolean
language sql immutable set search_path = public, private as $$
  select lower(normalize(coalesce(n, ''), NFKC)) ~ '(運営|公式|管理人|管理者|スタッフ|サポート|official|admin|staff|support|moderator|hi!|^hi$)';
$$;
create or replace function private.check_profile_name() returns trigger
language plpgsql security definer set search_path = public, private as $$
begin
  if private.reserved_name(new.name) and not private.is_admin(new.id) then
    raise exception 'reserved_name' using errcode = 'P0001', hint = 'この名前は使用できません';
  end if;
  return new;
end $$;
revoke all on function private.check_profile_name() from public, anon, authenticated;
drop trigger if exists profiles_reserved_name on public.profiles;
create trigger profiles_reserved_name before insert or update of name on public.profiles
  for each row execute function private.check_profile_name();

-- ---- 18歳未満を思わせる言葉は送れない（本番のマイグレーション hi_minor_words と同じ） ----
create or replace function private.minor_text(t text) returns boolean
language sql immutable set search_path = public, private as $$
  select regexp_replace(lower(normalize(coalesce(t, ''), NFKC)), '\s', '', 'g')
    ~ '(中学|中坊|小学|女子高生|男子高生|高校|未成年|ロリ|jk|jc|js[0-9]|(^|[^0-9a-z])(中|高)[1-3一二三](年|生|です|だよ|$)|(^|[^0-9])(1[0-7]|[1-9])(歳|さい|才))';
$$;
create table if not exists public.minor_flags (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.minor_flags enable row level security;
revoke all on public.minor_flags from anon, authenticated;
create or replace function public.flag_minor_attempt() returns void
language sql security definer set search_path = public, private as $$
  insert into minor_flags (user_id)
  select auth.uid() where exists (select 1 from profiles where id = auth.uid())
    and (select count(*) from minor_flags where user_id = auth.uid() and created_at > now() - interval '1 minute') < 5;
$$;
revoke all on function public.flag_minor_attempt() from public, anon;
grant execute on function public.flag_minor_attempt() to authenticated;
create or replace function private.check_minor_message() returns trigger
language plpgsql security definer set search_path = public, private as $$
begin
  if new.kind = 'text' and private.minor_text(new.body) then raise exception 'minor_word' using errcode = 'P0001'; end if;
  return new;
end $$;
drop trigger if exists messages_minor_word on public.messages;
create trigger messages_minor_word before insert on public.messages for each row execute function private.check_minor_message();
create or replace function private.check_profile_name() returns trigger
language plpgsql security definer set search_path = public, private as $$
begin
  if private.reserved_name(new.name) and not private.is_admin(new.id) then raise exception 'reserved_name' using errcode = 'P0001'; end if;
  if private.minor_text(new.name) or private.minor_text(new.bio) then raise exception 'minor_word' using errcode = 'P0001'; end if;
  return new;
end $$;
drop trigger if exists profiles_reserved_name on public.profiles;
create trigger profiles_reserved_name before insert or update of name, bio on public.profiles
  for each row execute function private.check_profile_name();
revoke all on function private.check_minor_message(), private.check_profile_name() from public, anon, authenticated;
-- 「18歳未満かもしれない」の通報は1件でも一時停止
create or replace function private.auto_suspend() returns trigger
language plpgsql security definer set search_path = public, private as $$
begin
  if new.reason = 'minor' or (select count(distinct reporter) from reports where reported = new.reported and not handled) >= 3 then
    update profiles set suspended = true where id = new.reported;
  end if;
  return new;
end $$;
-- admin_reports（minor_flags 列つき）、admin_mark_handled / admin_set_suspended（minor_flags も消す）は
-- マイグレーション hi_minor_words で置き換え済み。

-- ---- 性別は集めない・見せない・絞り込まない ----
alter table public.profiles alter column gender drop not null;
alter table public.profiles alter column gender drop default;
update public.profiles set gender = null;
revoke insert (gender), update (gender) on public.profiles from authenticated;
create or replace function private.drop_gender() returns trigger
language plpgsql set search_path = public, private as $$ begin new.gender := null; return new; end $$;
drop trigger if exists profiles_drop_gender on public.profiles;
create trigger profiles_drop_gender before insert or update on public.profiles for each row execute function private.drop_gender();
revoke all on function private.drop_gender() from public, anon, authenticated;

-- ---- 通報されたメディアの確認・削除 ----
create table if not exists private.media_moderation_log (
  message_id bigint primary key,
  admin_id uuid not null,
  removed_at timestamptz not null default now()
);
alter table private.media_moderation_log enable row level security;
revoke all on private.media_moderation_log from public, anon, authenticated;

create or replace function public.admin_media_info(p_reporter uuid, p_reported uuid, p_message bigint)
returns table (media_path text, kind text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_admin(auth.uid()) then raise exception 'not admin'; end if;
  if not exists (select 1 from public.reports r where r.reporter = p_reporter and r.reported = p_reported) then
    raise exception 'no report';
  end if;
  return query select m.media_path, m.kind from public.messages m
  where m.id = p_message and not m.unsent and m.kind in ('photo','video','voice')
    and m.media_path is not null
    and ((m.from_id = p_reporter and m.to_id = p_reported) or (m.from_id = p_reported and m.to_id = p_reporter))
    and not exists (select 1 from public.messages other where other.media_path = m.media_path and other.id <> m.id);
end $$;
revoke all on function public.admin_media_info(uuid, uuid, bigint) from public, anon;
grant execute on function public.admin_media_info(uuid, uuid, bigint) to authenticated;

-- Storage API で消した後に、表示と操作記録を更新する。サーバー専用。
create or replace function public.admin_finish_media_removal(p_admin uuid, p_reporter uuid, p_reported uuid, p_message bigint, p_path text)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_admin(p_admin) then raise exception 'not admin'; end if;
  if not exists (select 1 from public.reports r where r.reporter = p_reporter and r.reported = p_reported) then
    raise exception 'no report';
  end if;
  update public.messages m set body = '（運営により削除されました）', kind = 'text', media_path = null, media_size = null
  where m.id = p_message and m.media_path = p_path and not m.unsent and m.kind in ('photo','video','voice')
    and ((m.from_id = p_reporter and m.to_id = p_reported) or (m.from_id = p_reported and m.to_id = p_reporter))
    and not exists (select 1 from public.messages other where other.media_path = m.media_path and other.id <> m.id);
  if not found then return false; end if;
  insert into private.media_moderation_log(message_id, admin_id) values (p_message, p_admin)
    on conflict (message_id) do nothing;
  return true;
end $$;
revoke all on function public.admin_finish_media_removal(uuid, uuid, uuid, bigint, text) from public, anon, authenticated;
grant execute on function public.admin_finish_media_removal(uuid, uuid, uuid, bigint, text) to service_role;

-- ---- 通報・お問い合わせへの添付 ----
create table if not exists private.support_attachments (
  path text primary key,
  owner_id uuid not null,
  report_id bigint references public.reports(id) on delete cascade,
  inquiry_id bigint references public.inquiries(id) on delete cascade,
  created_at timestamptz not null default now(),
  check ((report_id is null) <> (inquiry_id is null))
);
alter table private.support_attachments enable row level security;
revoke all on private.support_attachments from public, anon, authenticated;
update storage.buckets set allowed_mime_types = array_append(allowed_mime_types, 'image/png')
 where id = 'media' and not ('image/png' = any(allowed_mime_types));

create or replace function private.link_support_media(p_path text, p_report bigint, p_inquiry bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or split_part(p_path, '/', 1) <> auth.uid()::text
     or not exists (select 1 from storage.objects o where o.bucket_id = 'media' and o.name = p_path
       and o.created_at > now() - interval '1 day') then raise exception 'invalid attachment'; end if;
  insert into private.support_attachments(path, owner_id, report_id, inquiry_id)
    values (p_path, auth.uid(), p_report, p_inquiry);
end $$;
revoke all on function private.link_support_media(text,bigint,bigint) from public, anon, authenticated;

create or replace function public.attach_report_media(p_reported uuid, p_path text)
returns void language plpgsql security definer set search_path = '' as $$
declare rid bigint;
begin
  select id into rid from public.reports where reporter = auth.uid() and reported = p_reported;
  if rid is null then raise exception 'no report'; end if;
  perform private.link_support_media(p_path, rid, null);
end $$;
create or replace function public.submit_inquiry_media(p_body text, p_path text)
returns void language plpgsql security definer set search_path = '' as $$
declare iid bigint;
begin
  if auth.uid() is null or not private.inquiry_ok(auth.uid()) then raise exception 'not allowed'; end if;
  insert into public.inquiries(from_id, body) values (auth.uid(), p_body) returning id into iid;
  perform private.link_support_media(p_path, null, iid);
end $$;
create or replace function public.admin_support_media(p_report bigint, p_inquiry bigint)
returns table(path text) language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_admin(auth.uid()) then raise exception 'not admin'; end if;
  return query select a.path from private.support_attachments a
    where ((p_report is not null and a.report_id = p_report) or (p_inquiry is not null and a.inquiry_id = p_inquiry))
      and a.created_at > now() - interval '3 days'
      and exists (select 1 from storage.objects o where o.bucket_id = 'media' and o.name = a.path);
end $$;
create or replace function private.is_support_media(p_path text)
returns boolean language sql stable security definer set search_path = '' as $$
  select private.is_admin(auth.uid()) and exists
    (select 1 from private.support_attachments a where a.path = p_path);
$$;
revoke all on function private.is_support_media(text) from public, anon;
grant execute on function private.is_support_media(text) to authenticated;
drop policy if exists "support media admin read" on storage.objects;
create policy "support media admin read" on storage.objects for select to authenticated
 using (bucket_id = 'media' and private.is_support_media(name));
revoke all on function public.attach_report_media(uuid,text), public.submit_inquiry_media(text,text), public.admin_support_media(bigint,bigint) from public, anon;
grant execute on function public.attach_report_media(uuid,text), public.submit_inquiry_media(text,text), public.admin_support_media(bigint,bigint) to authenticated;

create or replace function public.media_to_expire(p_days int default 3, p_limit int default 500)
returns table(name text) language sql stable security definer set search_path = '' as $$
  select o.name from storage.objects o where o.bucket_id = 'media' and (
    o.created_at < now() - make_interval(days => p_days)
    or (o.created_at < now() - interval '1 day'
      and not exists (select 1 from public.messages m where m.media_path = o.name)
      and not exists (select 1 from private.support_attachments a where a.path = o.name))
  ) order by o.created_at limit least(greatest(p_limit, 1), 1000);
$$;
revoke all on function public.media_to_expire(int,int) from public, anon, authenticated;
grant execute on function public.media_to_expire(int,int) to service_role;

create or replace function public.admin_support_media_list(p_kind text)
returns table(report_id bigint, inquiry_id bigint, source text, created_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_admin(auth.uid()) then raise exception 'not admin'; end if;
  if p_kind not in ('image','video') or p_kind is null then raise exception 'invalid kind'; end if;
  return query select a.report_id, a.inquiry_id, case when a.report_id is not null then '通報' else 'お問い合わせ' end, a.created_at
  from private.support_attachments a join storage.objects o on o.bucket_id = 'media' and o.name = a.path
  where a.created_at > now() - interval '3 days'
    and ((p_kind = 'image' and lower(a.path) ~ '[.](jpg|jpeg|png|webp)$')
      or (p_kind = 'video' and lower(a.path) ~ '[.](mp4|webm|mov)$'))
  order by a.created_at desc limit 100;
end $$;
revoke all on function public.admin_support_media_list(text) from public, anon;
grant execute on function public.admin_support_media_list(text) to authenticated;


-- ---------- 話題の部屋（試作） ----------
-- 部屋の投稿は参加者に表示する。個別メッセージは相互♡の友達に限る。
create table if not exists private.topic_messages (
  id bigint generated always as identity primary key,
  room text not null check (room in ('daily','music','games','books','food','art')),
  user_id uuid not null references public.profiles(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now()
);
create index if not exists topic_messages_room_time on private.topic_messages(room, id desc);
create index if not exists topic_messages_user_time on private.topic_messages(user_id, created_at desc);
create table if not exists private.topic_reports (
  message_id bigint not null references private.topic_messages(id) on delete cascade,
  reporter uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (message_id, reporter)
);
alter table private.topic_messages enable row level security;
alter table private.topic_reports enable row level security;
revoke all on private.topic_messages, private.topic_reports from public, anon, authenticated;

create or replace function public.topic_read(p_room text)
returns table(id bigint, user_id uuid, name text, color text, avatar text, bio text, body text)
language sql stable security definer set search_path = '' as $$
  select q.id, q.user_id, q.name, q.color, q.avatar, q.bio, q.body from (
    select m.id, m.user_id, p.name, p.color, p.avatar, p.bio, m.body
    from private.topic_messages m join public.profiles p on p.id = m.user_id
    where m.room = p_room and auth.uid() is not null
      and exists (select 1 from public.profiles me where me.id = auth.uid() and not me.suspended)
      and not p.suspended and not private.is_blocked_between(auth.uid(), m.user_id)
    order by m.id desc limit 50
  ) q order by q.id;
$$;

create or replace function public.topic_send(p_room text, p_body text)
returns bigint language plpgsql security definer set search_path = '' as $$
declare u uuid := auth.uid(); msg text := btrim(p_body); result bigint;
begin
  if u is null or not exists (select 1 from public.profiles where id = u and not suspended) then
    raise exception 'not_allowed';
  end if;
  if p_room is null or p_room not in ('daily','music','games','books','food','art')
    or msg is null or char_length(msg) not between 1 and 500 then raise exception 'invalid_message'; end if;
  if private.minor_text(msg) or msg ~* '(死ね|殺す|くたばれ|まんこ|ちんこ|セックス|sex|fuck|https?://|[[:alnum:]._%+-]+@[[:alnum:].-]+\.[[:alpha:]]{2,}|0[0-9]{1,4}[- ]?[0-9]{1,4}[- ]?[0-9]{3,4})' then
    raise exception 'filtered_message';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(u::text, 0));
  if (select count(*) from private.topic_messages where user_id = u and created_at > now() - interval '1 minute') >= 20 then
    raise exception 'rate_limited';
  end if;
  insert into private.topic_messages(room, user_id, body) values (p_room, u, msg) returning id into result;
  return result;
end $$;

create or replace function public.topic_report(p_message bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare u uuid := auth.uid();
begin
  if u is null or not exists (select 1 from public.profiles where id = u and not suspended)
    or not exists (select 1 from private.topic_messages where id = p_message and user_id <> u and not private.is_blocked_between(u, user_id)) then
    raise exception 'not_allowed';
  end if;
  insert into private.topic_reports(message_id, reporter) values (p_message, u) on conflict do nothing;
end $$;

create or replace function public.topic_admin_reports()
returns table(message_id bigint, room text, name text, body text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not private.is_admin(auth.uid()) then raise exception 'not_allowed'; end if;
  return query select m.id, m.room, p.name, m.body from private.topic_messages m
    join public.profiles p on p.id = m.user_id
    where exists (select 1 from private.topic_reports r where r.message_id = m.id)
    order by m.id desc limit 100;
end $$;

create or replace function public.topic_admin_delete(p_message bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not private.is_admin(auth.uid()) then raise exception 'not_allowed'; end if;
  delete from private.topic_messages where id = p_message
    and exists (select 1 from private.topic_reports where message_id = p_message);
  if not found then raise exception 'not_found'; end if;
end $$;

revoke all on function public.topic_read(text), public.topic_send(text,text),
  public.topic_report(bigint), public.topic_admin_reports(), public.topic_admin_delete(bigint)
  from public, anon;
grant execute on function public.topic_read(text), public.topic_send(text,text),
  public.topic_report(bigint), public.topic_admin_reports(), public.topic_admin_delete(bigint)
  to authenticated;

-- 既存の送信ポリシーに追加する制限。相互♡のない相手への個別送信を拒否する。
drop policy if exists "messages: friends only" on public.messages;
create policy "messages: friends only" on public.messages as restrictive
  for insert to authenticated with check (public.is_friend(to_id));
-- ---------- 話題の部屋ここまで ----------

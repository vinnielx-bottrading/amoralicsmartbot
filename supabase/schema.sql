-- =====================================================================
-- AMORALIC BOT STORE — Supabase schema
-- Chạy toàn bộ file này trong Supabase > SQL Editor (chạy lại nhiều lần vẫn an toàn).
-- Mọi bảng/hàm nằm trong schema riêng "amoralic" → không đụng tới dự án khác
-- dùng chung project. Sau khi chạy: Project Settings > Data API > Exposed schemas
-- → thêm "amoralic".
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;
create schema if not exists amoralic;          -- toàn bộ dữ liệu store nằm riêng ở schema này
create schema if not exists amoralic_private;  -- secret, không expose qua API

-- ---------------------------------------------------------------------
-- 1. PROFILES (khách hàng + admin)
-- ---------------------------------------------------------------------
create table if not exists amoralic.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  email       text,
  full_name   text,
  phone       text,
  zalo        text,
  role        text not null default 'customer' check (role in ('customer','admin')),
  note        text,
  created_at  timestamptz not null default now()
);

create or replace function amoralic.is_admin() returns boolean
language sql stable security definer set search_path = amoralic as $$
  select exists (select 1 from amoralic.profiles where id = auth.uid() and role = 'admin');
$$;

create or replace function amoralic.handle_new_user() returns trigger
language plpgsql security definer set search_path = amoralic as $$
begin
  -- chỉ tạo hồ sơ cho người đăng ký từ web AMORALIC (dự án khác dùng chung auth không bị ảnh hưởng)
  if coalesce(new.raw_user_meta_data->>'app','') <> 'amoralic' then return new; end if;
  insert into amoralic.profiles (id, email, full_name, phone, zalo)
  values (new.id, new.email,
          new.raw_user_meta_data->>'full_name',
          new.raw_user_meta_data->>'phone',
          new.raw_user_meta_data->>'zalo')
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists amoralic_on_auth_user_created on auth.users;
create trigger amoralic_on_auth_user_created after insert on auth.users
  for each row execute function amoralic.handle_new_user();

-- Tài khoản đã có sẵn (vd từ dự án khác) đăng nhập lần đầu → tự tạo hồ sơ
create or replace function amoralic.ensure_profile() returns void
language plpgsql security definer set search_path = amoralic as $$
begin
  if auth.uid() is null then return; end if;
  insert into amoralic.profiles (id, email)
  select id, email from auth.users where id = auth.uid()
  on conflict (id) do nothing;
end $$;

-- Khách không tự nâng quyền admin (SQL Editor vẫn đổi được vì auth.uid() = null)
create or replace function amoralic.protect_role() returns trigger
language plpgsql security definer set search_path = amoralic as $$
begin
  if new.role is distinct from old.role and auth.uid() is not null and not amoralic.is_admin() then
    new.role := old.role;
  end if;
  return new;
end $$;

drop trigger if exists trg_protect_role on amoralic.profiles;
create trigger trg_protect_role before update on amoralic.profiles
  for each row execute function amoralic.protect_role();

-- ---------------------------------------------------------------------
-- 2. BOTS & GÓI GIÁ
-- ---------------------------------------------------------------------
create table if not exists amoralic.bots (
  id               uuid primary key default gen_random_uuid(),
  slug             text unique not null,           -- mã bot, EA gửi lên khi check license
  name             text not null,
  tagline_vi       text, tagline_en text,
  description_vi   text, description_en text,
  strategy         text,                           -- Grid / Hedge / Breakout / Scalping ...
  symbols          text[] not null default '{}',
  timeframe        text,
  risk_level       smallint not null default 2 check (risk_level between 1 and 3),
  min_deposit_usd  numeric,
  features_vi      text[] not null default '{}',
  features_en      text[] not null default '{}',
  -- stats: {source:'backtest'|'live', period:'01/2024–10/2026', net_profit_pct, max_dd_pct, profit_factor, win_rate, trades}
  stats            jsonb not null default '{}'::jsonb,
  version          text,
  last_optimized   date,
  report_url       text,                           -- link báo cáo MT5 / Myfxbook
  file_path        text,                           -- đường dẫn file .ex5 trong bucket bot-files
  is_active        boolean not null default true,
  sort             int not null default 0,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);

-- Số ngày dùng thử miễn phí (0 = tắt dùng thử cho bot này)
alter table amoralic.bots add column if not exists trial_days int not null default 7 check (trial_days >= 0);

create table if not exists amoralic.plans (
  id             uuid primary key default gen_random_uuid(),
  bot_id         uuid not null references amoralic.bots(id) on delete cascade,
  kind           text not null check (kind in ('rent','buy')),
  name_vi        text, name_en text,
  duration_days  int,                 -- null = vĩnh viễn
  price_vnd      bigint not null check (price_vnd >= 0),
  price_usd      numeric,
  max_accounts   int not null default 1 check (max_accounts >= 1),
  is_active      boolean not null default true,
  sort           int not null default 0
);
create index if not exists plans_bot_idx on amoralic.plans(bot_id);

-- ---------------------------------------------------------------------
-- 3. ĐƠN HÀNG & LICENSE
-- ---------------------------------------------------------------------
create or replace function amoralic.gen_license_key() returns text
language plpgsql volatile set search_path = amoralic, extensions as $$
declare
  chars text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';  -- 32 ký tự, bỏ 0/O/1/I
  k text; i int; b bytea;
begin
  loop
    b := gen_random_bytes(12);
    k := 'AMRL';
    for i in 0..11 loop
      if i % 4 = 0 then k := k || '-'; end if;
      k := k || substr(chars, 1 + (get_byte(b, i) % 32), 1);
    end loop;
    exit when not exists (select 1 from amoralic.licenses where license_key = k);
  end loop;
  return k;
end $$;

create table if not exists amoralic.orders (
  id             uuid primary key default gen_random_uuid(),
  code           text unique not null default ('AM' || to_char(now() at time zone 'Asia/Ho_Chi_Minh','YYMMDD') || upper(substr(md5(gen_random_uuid()::text),1,4))),
  user_id        uuid not null references amoralic.profiles(id) on delete cascade,
  plan_id        uuid not null references amoralic.plans(id),
  bot_id         uuid not null references amoralic.bots(id),
  license_id     uuid,                -- gia hạn license có sẵn / license được tạo khi duyệt
  mt5_account    text,
  amount_vnd     bigint not null,
  status         text not null default 'pending' check (status in ('pending','paid','cancelled')),
  customer_note  text,
  admin_note     text,
  created_at     timestamptz not null default now(),
  approved_at    timestamptz
);
create index if not exists orders_user_idx on amoralic.orders(user_id);
create index if not exists orders_status_idx on amoralic.orders(status);

create table if not exists amoralic.licenses (
  id                  uuid primary key default gen_random_uuid(),
  license_key         text unique not null default amoralic.gen_license_key(),
  user_id             uuid references amoralic.profiles(id) on delete set null,
  bot_id              uuid not null references amoralic.bots(id) on delete cascade,
  order_id            uuid references amoralic.orders(id) on delete set null,
  kind                text not null check (kind in ('rent','buy','trial')),
  max_accounts        int not null default 1 check (max_accounts >= 1),
  accounts            text[] not null default '{}',   -- số tài khoản MT5 đã gắn
  expires_at          timestamptz,                    -- null = vĩnh viễn
  status              text not null default 'active' check (status in ('active','suspended','revoked')),
  note                text,
  last_check_at       timestamptz,
  last_check_account  text,
  created_at          timestamptz not null default now()
);
create index if not exists licenses_user_idx on amoralic.licenses(user_id);

-- Dấu vết dùng thử (không đổi khi gia hạn / sửa) để chặn dùng thử lặp lại
alter table amoralic.licenses add column if not exists trial_started_at timestamptz;
alter table amoralic.licenses add column if not exists trial_account text;

alter table amoralic.orders drop constraint if exists orders_license_fk;
alter table amoralic.orders add constraint orders_license_fk
  foreign key (license_id) references amoralic.licenses(id) on delete set null;

create table if not exists amoralic.license_checks (
  id          bigint generated always as identity primary key,
  license_id  uuid references amoralic.licenses(id) on delete cascade,
  account     text,
  server      text,
  version     text,
  ok          boolean not null,
  reason      text,
  created_at  timestamptz not null default now()
);
create index if not exists license_checks_lic_idx on amoralic.license_checks(license_id, created_at desc);

-- Cài đặt công khai (thông tin chuyển khoản, Zalo...)
create table if not exists amoralic.settings (
  key    text primary key,
  value  text
);
insert into amoralic.settings(key, value) values
  ('brand_name',    'AMORALIC SMART BOT'),
  ('zalo_phone',    '0989792860'),  -- không hiển thị dạng chữ trên web, chỉ dùng tạo link/QR
  ('zalo_link',     ''),            -- tùy chọn: link Zalo OA / link mời (ưu tiên hơn số điện thoại)
  ('bank_name',     ''),
  ('bank_bin',      ''),      -- mã BIN ngân hàng cho VietQR, vd 970436 (VCB)
  ('bank_account',  ''),
  ('bank_holder',   ''),
  ('contact_email', ''),
  ('telegram',      '')
on conflict (key) do nothing;

-- Secret ký phản hồi license (chỉ server + EA biết)
create table if not exists amoralic_private.secrets (name text primary key, value text not null);
insert into amoralic_private.secrets(name, value)
values ('license_hmac', encode(extensions.gen_random_bytes(32), 'hex'))
on conflict (name) do nothing;

-- ---------------------------------------------------------------------
-- 4. RPC — khách đặt đơn
-- ---------------------------------------------------------------------
create or replace function amoralic.place_order(
  p_plan uuid, p_account text default null, p_note text default null, p_renew uuid default null)
returns amoralic.orders
language plpgsql security definer set search_path = amoralic as $$
declare pl amoralic.plans; o amoralic.orders;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  perform amoralic.ensure_profile();
  if (select count(*) from amoralic.orders where user_id = auth.uid() and status = 'pending') >= 5 then
    raise exception 'too_many_pending';
  end if;
  select * into pl from amoralic.plans where id = p_plan and is_active;
  if not found then raise exception 'plan_not_found'; end if;
  if p_renew is not null and not exists (
      select 1 from amoralic.licenses where id = p_renew and user_id = auth.uid() and bot_id = pl.bot_id) then
    raise exception 'license_not_found';
  end if;
  insert into amoralic.orders (user_id, plan_id, bot_id, license_id, mt5_account, amount_vnd, customer_note)
  values (auth.uid(), pl.id, pl.bot_id, p_renew,
          nullif(regexp_replace(coalesce(p_account,''), '\D', '', 'g'), ''),
          pl.price_vnd, nullif(trim(coalesce(p_note,'')), ''))
  returning * into o;
  return o;
end $$;

-- ---------------------------------------------------------------------
-- 5. RPC — admin duyệt đơn → tạo / gia hạn license
-- ---------------------------------------------------------------------
create or replace function amoralic.approve_order(p_order uuid, p_admin_note text default null)
returns amoralic.licenses
language plpgsql security definer set search_path = amoralic as $$
declare o amoralic.orders; pl amoralic.plans; l amoralic.licenses;
begin
  if not amoralic.is_admin() then raise exception 'forbidden'; end if;
  select * into o from amoralic.orders where id = p_order for update;
  if not found then raise exception 'order_not_found'; end if;
  if o.status <> 'pending' then raise exception 'order_not_pending'; end if;
  select * into pl from amoralic.plans where id = o.plan_id;

  if o.license_id is not null then
    -- GIA HẠN
    select * into l from amoralic.licenses where id = o.license_id for update;
    update amoralic.licenses set
      expires_at = case
        when pl.duration_days is null then null                          -- mua đứt
        when l.expires_at is null then null                              -- đã vĩnh viễn
        else greatest(l.expires_at, now()) + make_interval(days => pl.duration_days) end,
      kind = case when pl.duration_days is null then 'buy'
                  when l.kind = 'trial' then pl.kind          -- dùng thử → chuyển thành thuê
                  else l.kind end,
      max_accounts = greatest(l.max_accounts, pl.max_accounts),
      status = 'active'
    where id = l.id returning * into l;
  else
    -- TẠO MỚI
    insert into amoralic.licenses (user_id, bot_id, order_id, kind, max_accounts, accounts, expires_at)
    values (o.user_id, o.bot_id, o.id, pl.kind, pl.max_accounts,
            case when o.mt5_account is null then '{}'::text[] else array[o.mt5_account] end,
            case when pl.duration_days is null then null else now() + make_interval(days => pl.duration_days) end)
    returning * into l;
  end if;

  update amoralic.orders set status = 'paid', approved_at = now(), license_id = l.id,
         admin_note = coalesce(p_admin_note, admin_note)
  where id = o.id;
  return l;
end $$;

create or replace function amoralic.admin_get_license_secret() returns text
language plpgsql security definer set search_path = amoralic as $$
begin
  if not amoralic.is_admin() then raise exception 'forbidden'; end if;
  return (select value from amoralic_private.secrets where name = 'license_hmac');
end $$;

-- ---------------------------------------------------------------------
-- 6. RPC — EA kiểm tra license (gọi bằng anon key qua WebRequest)
--    Chuỗi ký:  ok|KEY|ACCOUNT|EXP|NONCE|TS   (HMAC-SHA256, hex)
-- ---------------------------------------------------------------------
create or replace function amoralic.license_check(
  p_key text, p_bot text, p_account text,
  p_server text default null, p_nonce text default '', p_version text default null)
returns jsonb
language plpgsql security definer set search_path = amoralic, extensions as $$
declare
  l amoralic.licenses; v_slug text;
  v_key text := upper(trim(coalesce(p_key,'')));
  v_acc text := trim(coalesce(p_account,''));
  v_ok boolean := false; v_msg text := '';
  v_exp bigint := 0; v_ts bigint := extract(epoch from now())::bigint;
  v_secret text; v_sig text;
begin
  select * into l from amoralic.licenses where license_key = v_key for update;
  if not found then
    v_msg := 'invalid_key';
  else
    select slug into v_slug from amoralic.bots where id = l.bot_id;
    if v_slug is distinct from p_bot then v_msg := 'wrong_bot';
    elsif l.status <> 'active' then v_msg := l.status;
    elsif l.expires_at is not null and l.expires_at < now() then v_msg := 'expired';
    elsif v_acc = '' then v_msg := 'no_account';
    elsif v_acc = any(l.accounts) then v_ok := true;
    elsif coalesce(array_length(l.accounts, 1), 0) < l.max_accounts then
      update amoralic.licenses set accounts = array_append(accounts, v_acc) where id = l.id;
      v_ok := true;
    else v_msg := 'account_limit';
    end if;

    if l.expires_at is not null then v_exp := extract(epoch from l.expires_at)::bigint; end if;
    update amoralic.licenses set last_check_at = now(), last_check_account = v_acc where id = l.id;
    insert into amoralic.license_checks (license_id, account, server, version, ok, reason)
    values (l.id, v_acc, left(p_server, 80), left(p_version, 20), v_ok, nullif(v_msg, ''));
  end if;

  select value into v_secret from amoralic_private.secrets where name = 'license_hmac';
  v_sig := encode(hmac(
      (case when v_ok then '1' else '0' end) || '|' || v_key || '|' || v_acc || '|' ||
      v_exp::text || '|' || left(coalesce(p_nonce,''), 64) || '|' || v_ts::text,
      v_secret, 'sha256'), 'hex');

  return jsonb_build_object('ok', v_ok, 'msg', v_msg, 'exp', v_exp, 'ts', v_ts, 'sig', v_sig);
end $$;

-- ---------------------------------------------------------------------
-- 6b. RPC — khách tự kích hoạt dùng thử
--     1 lần / khách / bot, và 1 lần / số tài khoản MT5 / bot
-- ---------------------------------------------------------------------
create or replace function amoralic.start_trial(p_bot uuid, p_account text)
returns amoralic.licenses
language plpgsql security definer set search_path = amoralic as $$
declare b amoralic.bots; l amoralic.licenses;
  v_acc text := regexp_replace(coalesce(p_account,''), '\D', '', 'g');
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  perform amoralic.ensure_profile();
  select * into b from amoralic.bots where id = p_bot and is_active;
  if not found then raise exception 'bot_not_found'; end if;
  if b.trial_days <= 0 then raise exception 'trial_disabled'; end if;
  if length(v_acc) < 4 then raise exception 'account_required'; end if;
  perform pg_advisory_xact_lock(hashtext('trial:' || p_bot::text || ':' || v_acc));
  if exists (select 1 from amoralic.licenses where bot_id = p_bot and trial_started_at is not null and user_id = auth.uid()) then
    raise exception 'trial_used';
  end if;
  if exists (select 1 from amoralic.licenses where bot_id = p_bot and trial_started_at is not null
             and (v_acc = any(accounts) or trial_account = v_acc)) then
    raise exception 'trial_account_used';
  end if;
  insert into amoralic.licenses (user_id, bot_id, kind, max_accounts, accounts, expires_at, note, trial_started_at, trial_account)
  values (auth.uid(), p_bot, 'trial', 1, array[v_acc], now() + make_interval(days => b.trial_days), 'Dùng thử', now(), v_acc)
  returning * into l;
  return l;
end $$;

-- Quyền gọi hàm
revoke execute on function amoralic.start_trial(uuid, text) from public, anon;
grant  execute on function amoralic.start_trial(uuid, text) to authenticated;
revoke execute on function amoralic.approve_order(uuid, text) from public, anon;
revoke execute on function amoralic.admin_get_license_secret() from public, anon;
revoke execute on function amoralic.place_order(uuid, text, text, uuid) from public, anon;
grant  execute on function amoralic.approve_order(uuid, text) to authenticated;
grant  execute on function amoralic.admin_get_license_secret() to authenticated;
grant  execute on function amoralic.place_order(uuid, text, text, uuid) to authenticated;
grant  execute on function amoralic.license_check(text, text, text, text, text, text) to anon, authenticated;

-- ---------------------------------------------------------------------
-- 7. ROW LEVEL SECURITY
-- ---------------------------------------------------------------------
alter table amoralic.profiles        enable row level security;
alter table amoralic.bots            enable row level security;
alter table amoralic.plans           enable row level security;
alter table amoralic.orders          enable row level security;
alter table amoralic.licenses        enable row level security;
alter table amoralic.license_checks  enable row level security;
alter table amoralic.settings        enable row level security;

-- profiles
drop policy if exists p_profiles_sel on amoralic.profiles;
create policy p_profiles_sel on amoralic.profiles for select using (id = auth.uid() or amoralic.is_admin());
drop policy if exists p_profiles_upd on amoralic.profiles;
create policy p_profiles_upd on amoralic.profiles for update using (id = auth.uid() or amoralic.is_admin());

-- bots / plans: ai cũng xem được bản đang bán, admin toàn quyền
drop policy if exists p_bots_sel on amoralic.bots;
create policy p_bots_sel on amoralic.bots for select using (is_active or amoralic.is_admin());
drop policy if exists p_bots_adm on amoralic.bots;
create policy p_bots_adm on amoralic.bots for all using (amoralic.is_admin()) with check (amoralic.is_admin());

drop policy if exists p_plans_sel on amoralic.plans;
create policy p_plans_sel on amoralic.plans for select using (is_active or amoralic.is_admin());
drop policy if exists p_plans_adm on amoralic.plans;
create policy p_plans_adm on amoralic.plans for all using (amoralic.is_admin()) with check (amoralic.is_admin());

-- orders: khách xem đơn của mình (tạo qua place_order), admin toàn quyền
drop policy if exists p_orders_sel on amoralic.orders;
create policy p_orders_sel on amoralic.orders for select using (user_id = auth.uid() or amoralic.is_admin());
drop policy if exists p_orders_adm on amoralic.orders;
create policy p_orders_adm on amoralic.orders for all using (amoralic.is_admin()) with check (amoralic.is_admin());

-- licenses
drop policy if exists p_lic_sel on amoralic.licenses;
create policy p_lic_sel on amoralic.licenses for select using (user_id = auth.uid() or amoralic.is_admin());
drop policy if exists p_lic_adm on amoralic.licenses;
create policy p_lic_adm on amoralic.licenses for all using (amoralic.is_admin()) with check (amoralic.is_admin());

-- license_checks: chỉ admin
drop policy if exists p_chk_adm on amoralic.license_checks;
create policy p_chk_adm on amoralic.license_checks for select using (amoralic.is_admin());

-- settings: công khai đọc, admin ghi
drop policy if exists p_set_sel on amoralic.settings;
create policy p_set_sel on amoralic.settings for select using (true);
drop policy if exists p_set_adm on amoralic.settings;
create policy p_set_adm on amoralic.settings for all using (amoralic.is_admin()) with check (amoralic.is_admin());

-- ---------------------------------------------------------------------
-- 8. STORAGE — file .ex5 riêng tư, chỉ khách có license còn hạn tải được
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public) values ('amoralic-bot-files', 'amoralic-bot-files', false)
on conflict (id) do nothing;

drop policy if exists "amoralic bot files admin" on storage.objects;
create policy "amoralic bot files admin" on storage.objects for all to authenticated
  using (bucket_id = 'amoralic-bot-files' and amoralic.is_admin())
  with check (bucket_id = 'amoralic-bot-files' and amoralic.is_admin());

drop policy if exists "amoralic bot files licensed" on storage.objects;
create policy "amoralic bot files licensed" on storage.objects for select to authenticated
  using (bucket_id = 'amoralic-bot-files' and exists (
    select 1 from amoralic.licenses l join amoralic.bots b on b.id = l.bot_id
    where l.user_id = auth.uid() and l.status = 'active'
      and (l.expires_at is null or l.expires_at > now())
      and b.file_path = storage.objects.name));

-- ---------------------------------------------------------------------
-- 9. SAU KHI CHẠY XONG: đăng ký tài khoản trên web, rồi chạy dòng dưới
--    (thay email) để cấp quyền admin cho chính bạn:
-- update amoralic.profiles set role = 'admin' where email = 'ban@email.com';
-- ---------------------------------------------------------------------

-- ---------------------------------------------------------------------
-- 10. KHO MÃ NGUỒN (chỉ admin) — lưu .mq5/.mqh/.set/.zip theo phiên bản
-- ---------------------------------------------------------------------
create table if not exists amoralic.bot_sources (
  id          uuid primary key default gen_random_uuid(),
  bot_id      uuid references amoralic.bots(id) on delete set null,
  title       text not null,                 -- tên dễ nhớ, vd "Queen Hedge – bản thêm ATR"
  version     text,
  file_name   text not null,
  file_path   text not null unique,          -- đường dẫn trong bucket bot-source
  size_bytes  bigint,
  sha256      text,                          -- dấu vân tay file (bằng chứng bản quyền / kiểm tra toàn vẹn)
  notes       text,                          -- thay đổi trong phiên bản
  created_by  uuid default auth.uid(),
  created_at  timestamptz not null default now()
);
create index if not exists bot_sources_bot_idx on amoralic.bot_sources(bot_id, created_at desc);

alter table amoralic.bot_sources enable row level security;
drop policy if exists p_src_adm on amoralic.bot_sources;
create policy p_src_adm on amoralic.bot_sources for all using (amoralic.is_admin()) with check (amoralic.is_admin());

insert into storage.buckets (id, name, public) values ('amoralic-bot-source', 'amoralic-bot-source', false)
on conflict (id) do nothing;

drop policy if exists "amoralic bot source admin only" on storage.objects;
create policy "amoralic bot source admin only" on storage.objects for all to authenticated
  using (bucket_id = 'amoralic-bot-source' and amoralic.is_admin())
  with check (bucket_id = 'amoralic-bot-source' and amoralic.is_admin());

-- ---------------------------------------------------------------------
-- 11. QUYỀN TRUY CẬP SCHEMA (Data API) — dữ liệu vẫn được RLS bảo vệ
-- ---------------------------------------------------------------------
grant usage on schema amoralic to anon, authenticated, service_role;
grant select, insert, update, delete on all tables in schema amoralic to authenticated, service_role;
grant select on amoralic.bots, amoralic.plans, amoralic.settings to anon;
grant usage, select on all sequences in schema amoralic to authenticated, service_role;
grant execute on function amoralic.ensure_profile() to authenticated;
grant execute on function amoralic.is_admin() to anon, authenticated;
revoke all on schema amoralic_private from public, anon, authenticated;

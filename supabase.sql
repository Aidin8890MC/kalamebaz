-- کلمه‌باز: schema for Supabase (SQL Editor -> Run)
create table public.profiles(
  id uuid primary key references auth.users(id) on delete cascade,
  username text not null,
  is_admin boolean not null default false,
  banned boolean not null default false,
  debug_on boolean not null default false,
  save jsonb,
  ta_best int not null default 0,
  ta_words int not null default 0,
  levels int not null default 0,
  ach int not null default 0,
  words int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint username_fmt check (username ~ '^[A-Za-z0-9_]{3,14}$')
);
create unique index profiles_username_lower on public.profiles(lower(username));
-- فقط یک ادمین می‌تواند وجود داشته باشد
create unique index profiles_single_admin on public.profiles(is_admin) where is_admin;

create table public.site_settings(
  id int primary key default 1 check (id = 1),
  cheats_for_all boolean not null default false,
  theme text not null default 'user' check (theme in ('user','classic','dark','neon')),
  announcement text not null default '',
  maintenance boolean not null default false
);
insert into public.site_settings default values;

alter table public.profiles enable row level security;
alter table public.site_settings enable row level security;
create policy "own profile" on public.profiles for select using (id = auth.uid());
create policy "settings readable" on public.site_settings for select using (true);

create view public.leaderboard as
  select username, ta_best, ta_words, levels, ach, words from public.profiles where not banned;
grant select on public.leaderboard to anon, authenticated;

-- اولین حساب با نام Aidin ادمین می‌شود (نام‌ها بدون توجه به حروف بزرگ/کوچک یکتا هستند)
create function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare u text := coalesce(new.raw_user_meta_data->>'username','');
begin
  insert into public.profiles(id, username, is_admin)
  values (new.id, u, lower(u) = 'aidin' and not exists (select 1 from public.profiles where is_admin));
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

create function public.me() returns jsonb language sql security definer set search_path = public as $$
  select jsonb_build_object('id',id,'username',username,'is_admin',is_admin,'banned',banned,
    'debug_on',debug_on and is_admin,'save',save) from public.profiles where id = auth.uid();
$$;

create function public.save_progress(p_save jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare r public.profiles;
begin
  select * into r from public.profiles where id = auth.uid();
  if r.id is null or r.banned then raise exception 'banned'; end if;
  update public.profiles set
    save = p_save,
    ta_best  = least(greatest(coalesce((p_save->>'taB')::int,0),0),2000),
    ta_words = least(greatest(coalesce((p_save->>'taW')::int,0),0),200),
    levels   = least((select count(*) from jsonb_object_keys(coalesce(p_save->'done','{}'::jsonb))),150),
    ach      = least((select count(*) from jsonb_object_keys(coalesce(p_save->'ach','{}'::jsonb))),50),
    words    = least(greatest(coalesce((p_save->>'words')::int,0),0),1000000),
    updated_at = now()
  where id = auth.uid();
end $$;

-- کدها فقط روی سرور هستند و در کد سایت وجود ندارند
create function public.redeem_cheat(p_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.profiles; s public.site_settings; c text := lower(trim(p_code)); act text;
begin
  select * into r from public.profiles where id = auth.uid();
  if r.id is null or r.banned then return jsonb_build_object('ok',false,'err','invalid'); end if;
  if c = 'debugedmode' then
    if not r.is_admin then return jsonb_build_object('ok',false,'err','invalid'); end if;
    update public.profiles set debug_on = true where id = r.id;
    return jsonb_build_object('ok',true,'action','debug');
  end if;
  select * into s from public.site_settings where id = 1;
  if not (r.is_admin or s.cheats_for_all) then return jsonb_build_object('ok',false,'err','locked'); end if;
  act := case c when '1mmoney' then 'money' when 'levelspam' then 'spam' when 'levelspamoff' then 'spamoff'
                when 'hintall' then 'hintall' when 'hintalloff' then 'hintalloff' end;
  if act is null then return jsonb_build_object('ok',false,'err','invalid'); end if;
  return jsonb_build_object('ok',true,'action',act);
end $$;

create function public.admin_guard() returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.profiles where id = auth.uid() and is_admin and not banned) then
    raise exception 'forbidden';
  end if;
end $$;

create function public.admin_list_users() returns table(id uuid, username text, is_admin boolean, banned boolean,
  levels int, ta_best int, ach int, created_at timestamptz)
language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_guard();
  return query select p.id,p.username,p.is_admin,p.banned,p.levels,p.ta_best,p.ach,p.created_at
    from public.profiles p order by p.created_at;
end $$;

create function public.admin_set_ban(p_id uuid, p_banned boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_guard();
  if p_id = auth.uid() then raise exception 'self'; end if;
  update public.profiles set banned = p_banned where id = p_id;
end $$;

create function public.admin_reset_user(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_guard();
  update public.profiles set save=null, ta_best=0, ta_words=0, levels=0, ach=0, words=0 where id = p_id;
end $$;

create function public.admin_set_site(p_cheats boolean, p_theme text, p_ann text, p_maint boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_guard();
  update public.site_settings set cheats_for_all = p_cheats, theme = p_theme,
    announcement = left(coalesce(p_ann,''),200), maintenance = p_maint where id = 1;
end $$;

create function public.admin_debug_off() returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.admin_guard();
  update public.profiles set debug_on = false where id = auth.uid();
end $$;

-- دسترسی: فقط کاربران واردشده
revoke execute on all functions in schema public from public, anon;
grant execute on function public.me(), public.save_progress(jsonb), public.redeem_cheat(text),
  public.admin_list_users(), public.admin_set_ban(uuid,boolean), public.admin_reset_user(uuid),
  public.admin_set_site(boolean,text,text,boolean), public.admin_debug_off() to authenticated;
grant select on public.site_settings to anon, authenticated;

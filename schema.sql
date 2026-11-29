-- ============================================================
-- StartNow — قاعدة بيانات Supabase
-- الصقه كاملاً في SQL Editor ثم اضغط Run مرة واحدة.
-- ============================================================

-- ---------- جداول ----------
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique check (username ~ '^[a-z0-9_.-]{3,30}$'),
  display_name text not null check (char_length(display_name) between 1 and 60),
  role text not null default 'user' check (role in ('user', 'admin')),
  disabled boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists public.quotes (
  id bigint generated always as identity primary key,
  ar text not null check (char_length(ar) between 1 and 300),
  en text not null default '' check (char_length(en) <= 300),
  cat text not null check (cat in ('start', 'low_energy', 'focus', 'comeback', 'achievement')),
  author text not null default '' check (char_length(author) <= 100),
  active boolean not null default true
);

create table if not exists public.rooms (
  id bigint generated always as identity primary key,
  code char(6) not null unique,
  name text not null check (char_length(name) between 1 and 60),
  goal text not null check (char_length(goal) between 1 and 120),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  starts_on date not null,
  ends_on date not null,
  created_at timestamptz not null default now()
);

create table if not exists public.room_members (
  room_id bigint not null references public.rooms(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (room_id, user_id)
);

create table if not exists public.room_checkins (
  room_id bigint not null references public.rooms(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  day date not null,
  primary key (room_id, user_id, day)
);

create table if not exists public.room_rests (
  room_id bigint not null references public.rooms(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  day date not null,
  primary key (room_id, user_id, day)
);

-- ---------- دوال مساعدة ----------
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and role = 'admin' and disabled = false);
$$;

create or replace function public.is_member(r bigint)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.room_members where room_id = r and user_id = auth.uid());
$$;

-- "اليوم" حسب توقيت الجزائر
create or replace function public.algiers_today()
returns date language sql stable as $$
  select (now() at time zone 'Africa/Algiers')::date;
$$;

-- ---------- حماية الصفوف (RLS) ----------
alter table public.profiles enable row level security;
alter table public.quotes enable row level security;
alter table public.rooms enable row level security;
alter table public.room_members enable row level security;
alter table public.room_checkins enable row level security;
alter table public.room_rests enable row level security;

-- المستخدم يقرأ ملفه فقط، والمسؤول يقرأ الكل
create policy profiles_read on public.profiles for select
  using (id = auth.uid() or public.is_admin());

-- الجميع يقرأ العبارات المفعّلة، والمسؤول يدير الكل
create policy quotes_read on public.quotes for select
  using (active or public.is_admin());
create policy quotes_admin_write on public.quotes for all
  using (public.is_admin()) with check (public.is_admin());

-- العضو يقرأ غرفته فقط
create policy rooms_read on public.rooms for select
  using (public.is_member(id));
create policy room_members_read on public.room_members for select
  using (public.is_member(room_id));

-- room_checkins و room_rests بلا سياسات: لا يصل إليها العميل مباشرة، فقط عبر الدوال أدناه

-- ---------- الغرف: كل العمليات عبر دوال آمنة ----------
create or replace function public.create_room(p_name text, p_goal text, p_days int)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_alpha text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_code text; v_id bigint; v_today date := public.algiers_today();
  i int; tries int := 0;
begin
  if auth.uid() is null then raise exception 'not logged in'; end if;
  if p_days not in (7, 14, 30) then raise exception 'invalid days'; end if;
  if char_length(trim(p_name)) not between 1 and 60 then raise exception 'invalid name'; end if;
  if char_length(trim(p_goal)) not between 1 and 120 then raise exception 'invalid goal'; end if;
  loop
    v_code := '';
    for i in 1..6 loop
      v_code := v_code || substr(v_alpha, 1 + floor(random() * length(v_alpha))::int, 1);
    end loop;
    begin
      insert into public.rooms (code, name, goal, owner_id, starts_on, ends_on)
      values (v_code, trim(p_name), trim(p_goal), auth.uid(), v_today, v_today + (p_days - 1))
      returning id into v_id;
      exit;
    exception when unique_violation then
      tries := tries + 1;
      if tries > 5 then raise exception 'try again'; end if;
    end;
  end loop;
  insert into public.room_members (room_id, user_id) values (v_id, auth.uid());
  return json_build_object('id', v_id, 'code', v_code);
end $$;

create or replace function public.join_room(p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare r public.rooms; cnt int;
begin
  if auth.uid() is null then raise exception 'not logged in'; end if;
  select * into r from public.rooms where code = upper(trim(p_code));
  if not found then raise exception 'invalid code'; end if;
  if public.algiers_today() > r.ends_on then raise exception 'challenge ended'; end if;
  if exists (select 1 from public.room_members where room_id = r.id and user_id = auth.uid()) then
    return json_build_object('id', r.id);
  end if;
  select count(*) into cnt from public.room_members where room_id = r.id;
  if cnt >= 12 then raise exception 'room is full'; end if;
  insert into public.room_members (room_id, user_id) values (r.id, auth.uid());
  return json_build_object('id', r.id);
end $$;

create or replace function public.leave_room(p_room bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_member(p_room) then raise exception 'not a member'; end if;
  if exists (select 1 from public.rooms where id = p_room and owner_id = auth.uid()) then
    raise exception 'owner cannot leave';
  end if;
  delete from public.room_members where room_id = p_room and user_id = auth.uid();
end $$;

create or replace function public.delete_room(p_room bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.rooms where id = p_room and (owner_id = auth.uid() or public.is_admin())) then
    raise exception 'only the owner can delete';
  end if;
  delete from public.rooms where id = p_room;
end $$;

create or replace function public.room_checkin(p_room bigint)
returns void language plpgsql security definer set search_path = public as $$
declare r public.rooms; v_today date := public.algiers_today();
begin
  if not public.is_member(p_room) then raise exception 'not a member'; end if;
  select * into r from public.rooms where id = p_room;
  if v_today < r.starts_on or v_today > r.ends_on then raise exception 'not active'; end if;
  insert into public.room_checkins (room_id, user_id, day) values (p_room, auth.uid(), v_today)
  on conflict do nothing;
end $$;

create or replace function public.room_rest(p_room bigint)
returns void language plpgsql security definer set search_path = public as $$
declare r public.rooms; v_today date := public.algiers_today();
        v_mon date := date_trunc('week', public.algiers_today())::date;
begin
  if not public.is_member(p_room) then raise exception 'not a member'; end if;
  select * into r from public.rooms where id = p_room;
  if v_today < r.starts_on or v_today > r.ends_on then raise exception 'not active'; end if;
  if exists (select 1 from public.room_rests where room_id = p_room and user_id = auth.uid()
             and day between v_mon and v_mon + 6) then
    raise exception 'rest already used this week';
  end if;
  insert into public.room_rests (room_id, user_id, day) values (p_room, auth.uid(), v_today)
  on conflict do nothing;
end $$;

-- قائمة غرفي
create or replace function public.my_rooms()
returns json language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(t), '[]'::json) from (
    select r.id, r.name, r.goal, r.starts_on, r.ends_on,
           (r.owner_id = auth.uid()) as is_owner,
           (select count(*) from public.room_members x where x.room_id = r.id) as members,
           case when public.algiers_today() < r.starts_on then 'upcoming'
                when public.algiers_today() > r.ends_on then 'ended'
                else 'active' end as status
    from public.rooms r
    join public.room_members m on m.room_id = r.id and m.user_id = auth.uid()
    order by r.created_at desc
  ) t;
$$;

-- بيانات الغرفة للأعضاء: أيام الإنجاز وأيام الراحة لكل عضو (بلا مهام خاصة)
create or replace function public.room_board(p_room bigint)
returns json language plpgsql security definer set search_path = public as $$
declare
  r public.rooms;
  v_today date := public.algiers_today();
  v_mon date := date_trunc('week', public.algiers_today())::date;
  result json;
begin
  if not public.is_member(p_room) then raise exception 'not a member'; end if;
  select * into r from public.rooms where id = p_room;
  select json_build_object(
    'today', v_today,
    'room', json_build_object(
      'id', r.id, 'name', r.name, 'goal', r.goal, 'code', r.code,
      'starts_on', r.starts_on, 'ends_on', r.ends_on,
      'status', case when v_today < r.starts_on then 'upcoming'
                     when v_today > r.ends_on then 'ended' else 'active' end,
      'is_owner', (r.owner_id = auth.uid())),
    'board', coalesce((
      select json_agg(json_build_object(
        'id', p.id,
        'name', p.display_name,
        'days', coalesce((select json_agg(c.day order by c.day) from public.room_checkins c
                          where c.room_id = p_room and c.user_id = p.id), '[]'::json),
        'rests', coalesce((select json_agg(x.day) from public.room_rests x
                           where x.room_id = p_room and x.user_id = p.id), '[]'::json)))
      from public.room_members m join public.profiles p on p.id = m.user_id
      where m.room_id = p_room), '[]'::json),
    'me', json_build_object(
      'checked_today', exists (select 1 from public.room_checkins c
                               where c.room_id = p_room and c.user_id = auth.uid() and c.day = v_today),
      'rested_today', exists (select 1 from public.room_rests x
                              where x.room_id = p_room and x.user_id = auth.uid() and x.day = v_today),
      'rest_used_week', exists (select 1 from public.room_rests x
                                where x.room_id = p_room and x.user_id = auth.uid()
                                  and x.day between v_mon and v_mon + 6))
  ) into result;
  return result;
end $$;

-- ---------- الصلاحيات: الدوال للمستخدمين المسجّلين فقط ----------
revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated;

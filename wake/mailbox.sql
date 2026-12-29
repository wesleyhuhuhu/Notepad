-- The mailbox between the website or app and the Pico that wakes the PC, for a Supabase project (the free
-- plan is enough). A page or phone leaves a note (pc_wake), the Pico looks for one every few seconds
-- (pc_look) and says whether the PC is asleep (pc_say). Nothing else can be read or changed from outside.
--
-- Everything needs the PC's secret name, which bridge/sleep.js makes up. Only its SHA-256 is kept here:
--   insert into pc.names (hash, per_hour) values ('<what the bridge's log shows>', 60);
-- A name that everyone can read (DEFAULT_WAKER in docs/index.html) may only leave notes, a few an hour:
--   insert into pc.names (hash, per_hour, trusted) values ('<its SHA-256>', 4, false);

create schema pc;
revoke all on schema pc from public;

create table pc.names (
  hash text primary key,
  per_hour int not null,
  trusted boolean not null default true
);
create table pc.state (
  one boolean primary key default true check (one),
  asleep boolean not null default false,
  note bigint not null default 0,
  note_at timestamptz
);
create table pc.taken (
  hash text not null references pc.names on delete cascade,
  at timestamptz not null default now()
);
create index on pc.taken (hash, at);
insert into pc.state default values;

alter table pc.names enable row level security;
alter table pc.state enable row level security;
alter table pc.taken enable row level security;

-- Its row, or "404 unknown name".
create function pc.known(name text, need_trust boolean) returns pc.names
language plpgsql stable set search_path = '' as $$
declare n pc.names;
begin
  select * into n from pc.names where hash = encode(sha256(convert_to(name, 'UTF8')), 'hex') and (trusted or not need_trust);
  if not found then raise sqlstate 'PT404' using message = 'unknown name'; end if;
  return n;
end $$;

create function public.pc_wake(name text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare n pc.names := pc.known(name, false);
begin
  perform 1 from pc.state for update; -- one after the other, so the count is right
  delete from pc.taken where at < now() - interval '1 hour';
  if (select count(*) from pc.taken t where t.hash = n.hash) >= n.per_hour then return false; end if;
  insert into pc.taken (hash) values (n.hash);
  update pc.state set note = note + 1, note_at = now() where one;
  return true;
end $$;

create function public.pc_look(name text) returns json
language plpgsql security definer set search_path = '' as $$
begin
  perform pc.known(name, true);
  return (select json_build_object('asleep', asleep, 'note', note, 'age', extract(epoch from now() - note_at)::int) from pc.state);
end $$;

create function public.pc_say(name text, asleep boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  perform pc.known(name, true);
  update pc.state set asleep = pc_say.asleep where one;
  return true;
end $$;

revoke all on all functions in schema pc from public;
revoke all on function public.pc_wake(text), public.pc_look(text), public.pc_say(text, boolean) from public, anon, authenticated;
grant execute on function public.pc_wake(text), public.pc_look(text), public.pc_say(text, boolean) to anon;

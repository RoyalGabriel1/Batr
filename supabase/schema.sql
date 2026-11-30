-- ============================================================================
-- BATR — Supabase schema
-- Paste this whole file into Supabase → SQL Editor → Run.
-- Safe to run once on a fresh project.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- Enums (mirror src/lib/types.ts)
-- ---------------------------------------------------------------------------
create type offer_type       as enum ('item', 'service');
create type offer_category   as enum (
  'electronics', 'clothing_accessories', 'home_garden', 'books_media',
  'sports_outdoors', 'music', 'tools', 'lessons_tutoring', 'beauty_hair',
  'repairs', 'design_digital'
);
create type offer_condition  as enum ('new', 'like_new', 'good', 'fair');
create type exchange_mode    as enum ('swap', 'swap_cash');
create type handover_method  as enum ('collection', 'public_place', 'delivery');
create type offer_status     as enum ('active', 'paused', 'closed');
create type thread_status    as enum ('your_turn', 'waiting', 'agreed', 'closed');
create type thread_outcome   as enum ('declined', 'withdrawn', 'cancelled', 'completed');

-- ---------------------------------------------------------------------------
-- Profiles (1:1 with auth.users)
-- ---------------------------------------------------------------------------
create table public.profiles (
  id         uuid primary key references auth.users (id) on delete cascade,
  name       text not null default '',
  area       text not null default '',
  since      date not null default now(),
  rating     numeric(2, 1) not null default 0,
  trades     integer not null default 0,
  avatar_url text,
  created_at timestamptz not null default now()
);

-- Create a profile automatically when someone signs up.
create function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, name, area)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'name', ''),
    coalesce(new.raw_user_meta_data ->> 'area', '')
  );
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------------
-- Offers
-- ---------------------------------------------------------------------------
create table public.offers (
  id          uuid primary key default gen_random_uuid(),
  owner_id    uuid not null references public.profiles (id) on delete cascade,
  title       text not null,
  type        offer_type not null,
  category    offer_category not null,
  condition   offer_condition,
  offering    text not null,
  wants       text not null,
  description text not null default '',
  area        text not null,
  exchange    exchange_mode not null default 'swap',
  handover    handover_method[] not null default '{}',
  estimate    integer,
  photos      text[] not null default '{}',
  status      offer_status not null default 'active',
  created_at  timestamptz not null default now()
);

create index offers_created_at_idx on public.offers (created_at desc);
create index offers_owner_idx      on public.offers (owner_id);
create index offers_category_idx   on public.offers (category);

-- ---------------------------------------------------------------------------
-- Threads (a proposal between an offer's owner and the member who proposed)
-- ---------------------------------------------------------------------------
create table public.threads (
  id                       uuid primary key default gen_random_uuid(),
  offer_id                 uuid not null references public.offers (id) on delete cascade,
  owner_id                 uuid not null references public.profiles (id) on delete cascade,
  proposer_id              uuid not null references public.profiles (id) on delete cascade,
  status                   thread_status not null default 'waiting',
  outcome                  thread_outcome,
  owner_last_read_at       timestamptz not null default now(),
  proposer_last_read_at    timestamptz not null default now(),
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  unique (offer_id, proposer_id)
);

create index threads_owner_idx    on public.threads (owner_id);
create index threads_proposer_idx on public.threads (proposer_id);

create function public.touch_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create trigger threads_touch_updated_at
  before update on public.threads
  for each row execute function public.touch_updated_at();

-- ---------------------------------------------------------------------------
-- Revisions (forward-only; acceptance names one revision)
-- ---------------------------------------------------------------------------
create table public.revisions (
  id          uuid primary key default gen_random_uuid(),
  thread_id   uuid not null references public.threads (id) on delete cascade,
  n           integer not null,
  author_id   uuid not null references public.profiles (id) on delete cascade,
  owner_gives text not null default '',
  other_gives text not null default '',
  cash        integer,
  note        text,
  created_at  timestamptz not null default now(),
  unique (thread_id, n)
);

-- ---------------------------------------------------------------------------
-- Messages
-- ---------------------------------------------------------------------------
create table public.messages (
  id         uuid primary key default gen_random_uuid(),
  thread_id  uuid not null references public.threads (id) on delete cascade,
  author_id  uuid not null references public.profiles (id) on delete cascade,
  text       text not null,
  created_at timestamptz not null default now()
);

create index messages_thread_idx on public.messages (thread_id, created_at);

-- ---------------------------------------------------------------------------
-- Saved / liked offers
-- ---------------------------------------------------------------------------
create table public.saved_offers (
  user_id    uuid not null references public.profiles (id) on delete cascade,
  offer_id   uuid not null references public.offers (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, offer_id)
);

create table public.liked_offers (
  user_id    uuid not null references public.profiles (id) on delete cascade,
  offer_id   uuid not null references public.offers (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, offer_id)
);

-- ============================================================================
-- Row Level Security
-- ============================================================================
alter table public.profiles      enable row level security;
alter table public.offers        enable row level security;
alter table public.threads       enable row level security;
alter table public.revisions     enable row level security;
alter table public.messages      enable row level security;
alter table public.saved_offers  enable row level security;
alter table public.liked_offers  enable row level security;

-- Profiles: readable by everyone; only you can update your own.
create policy "profiles readable by all"
  on public.profiles for select using (true);
create policy "update own profile"
  on public.profiles for update using (auth.uid() = id);

-- Offers: read active offers (or your own); only you can change your own.
create policy "read active or own offers"
  on public.offers for select
  using (status = 'active' or owner_id = auth.uid());
create policy "insert own offers"
  on public.offers for insert with check (owner_id = auth.uid());
create policy "update own offers"
  on public.offers for update using (owner_id = auth.uid());
create policy "delete own offers"
  on public.offers for delete using (owner_id = auth.uid());

-- Threads: only the two participants.
create policy "participants read threads"
  on public.threads for select
  using (auth.uid() = owner_id or auth.uid() = proposer_id);
create policy "proposer creates thread"
  on public.threads for insert with check (auth.uid() = proposer_id);
create policy "participants update threads"
  on public.threads for update
  using (auth.uid() = owner_id or auth.uid() = proposer_id);

-- Revisions: only thread participants.
create policy "participants read revisions"
  on public.revisions for select
  using (exists (
    select 1 from public.threads t
    where t.id = thread_id and (auth.uid() = t.owner_id or auth.uid() = t.proposer_id)
  ));
create policy "participants insert revisions"
  on public.revisions for insert
  with check (
    author_id = auth.uid()
    and exists (
      select 1 from public.threads t
      where t.id = thread_id and (auth.uid() = t.owner_id or auth.uid() = t.proposer_id)
    )
  );

-- Messages: only thread participants.
create policy "participants read messages"
  on public.messages for select
  using (exists (
    select 1 from public.threads t
    where t.id = thread_id and (auth.uid() = t.owner_id or auth.uid() = t.proposer_id)
  ));
create policy "participants insert messages"
  on public.messages for insert
  with check (
    author_id = auth.uid()
    and exists (
      select 1 from public.threads t
      where t.id = thread_id and (auth.uid() = t.owner_id or auth.uid() = t.proposer_id)
    )
  );

-- Saved / liked: your own rows only.
create policy "own saved offers"
  on public.saved_offers for all
  using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy "own liked offers"
  on public.liked_offers for all
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- ============================================================================
-- Storage: public bucket for offer photos, uploaded under <user-id>/...
-- ============================================================================
insert into storage.buckets (id, name, public)
values ('offer-photos', 'offer-photos', true)
on conflict (id) do nothing;

create policy "public read offer photos"
  on storage.objects for select
  using (bucket_id = 'offer-photos');

create policy "users upload own offer photos"
  on storage.objects for insert
  with check (
    bucket_id = 'offer-photos'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

create policy "users update own offer photos"
  on storage.objects for update
  using (
    bucket_id = 'offer-photos'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

create policy "users delete own offer photos"
  on storage.objects for delete
  using (
    bucket_id = 'offer-photos'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

-- ============================================================================
-- Realtime: stream new messages and thread updates to the other participant
-- ============================================================================
alter publication supabase_realtime add table public.messages;
alter publication supabase_realtime add table public.threads;

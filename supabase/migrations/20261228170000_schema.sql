-- Personal newsfeed: tables, access rules, feed view, sources.
-- Run once in the Supabase SQL editor. Safe to re-run.

-- ---------- Access: only you ----------
create table if not exists public.owner (
  user_id uuid primary key references auth.users(id) on delete cascade
);

create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.owner where user_id = (select auth.uid()));
$$;

-- ---------- Content ----------
create table if not exists public.sources (
  id              bigint generated always as identity primary key,
  name            text not null,
  feed_url        text not null unique check (feed_url ~ '^https?://'),
  site_url        text,
  kind            text not null check (kind in ('news','newsletter','org')),
  language        text not null default 'en',
  requires_login  boolean not null default false,  -- app opens the web page, where you are signed in
  priority        int  not null default 0,         -- an article in two feeds belongs to the higher priority
  daily_cap       int,                             -- max shown per day; null = no cap
  keep_days       int  not null default 120,       -- how long items stay in the feed
  poll_minutes    int  not null default 360,
  active          boolean not null default true,
  etag            text,
  last_modified   text,
  last_queued_at  timestamptz,
  last_success_at timestamptz,
  last_error      text,
  created_at      timestamptz not null default now()
);

create table if not exists public.articles (
  id            bigint generated always as identity primary key,
  source_id     bigint not null references public.sources(id) on delete cascade,
  url           text not null unique,
  title         text not null,
  author        text,
  summary       text,
  content_html  text,
  image_url     text,
  word_count    int,                               -- null when the feed has no full text
  has_full_text boolean not null default false,
  published_at  timestamptz not null,
  fetched_at    timestamptz not null default now()
);
create index if not exists articles_source_published on public.articles (source_id, published_at desc);

-- ---------- Behaviour log: what the ranking will learn from ----------
create table if not exists public.impressions (     -- shown on screen, once per day
  article_id bigint not null references public.articles(id) on delete cascade,
  day        date not null default ((now() at time zone 'Europe/Stockholm')::date),
  position   int,
  shown_at   timestamptz not null default now(),
  primary key (article_id, day)
);

create table if not exists public.reads (           -- one row per time you open an article
  id             uuid primary key,                  -- generated in the app
  article_id     bigint not null references public.articles(id) on delete cascade,
  surface        text not null check (surface in ('reader','web')),
  opened_at      timestamptz not null default now(),
  active_seconds int  not null default 0 check (active_seconds >= 0),
  max_scroll     real not null default 0 check (max_scroll between 0 and 1),
  page_words     int                                -- measured on web pages
);
create index if not exists reads_article on public.reads (article_id);

create table if not exists public.article_state (
  article_id   bigint primary key references public.articles(id) on delete cascade,
  vote         smallint not null default 0 check (vote in (-1,0,1)),
  saved        boolean not null default false,
  dismissed_at timestamptz,
  updated_at   timestamptz not null default now()
);

-- ---------- Views the app reads ----------
create or replace view public.feed with (security_invoker = true) as
with ranked as (
  select a.*, row_number() over (
      partition by a.source_id, (a.published_at at time zone 'Europe/Stockholm')::date
      order by a.published_at desc, a.id desc) as day_rank
  from public.articles a
)
select r.id, r.title, r.author, r.summary, r.url, r.image_url, r.published_at,
       r.has_full_text, r.word_count,
       case when r.word_count is not null
            then greatest(1, round(r.word_count / 230.0))::int end as est_minutes,
       s.id as source_id, s.name as source_name, s.kind, s.language, s.requires_login,
       coalesce(st.vote, 0::smallint) as vote,
       coalesce(st.saved, false) as saved,
       exists (select 1 from public.reads x where x.article_id = r.id) as is_read
from ranked r
join public.sources s on s.id = r.source_id
left join public.article_state st on st.article_id = r.id
where s.active
  and (s.daily_cap is null or r.day_rank <= s.daily_cap)
  and r.published_at > now() - make_interval(days => s.keep_days)
  and st.dismissed_at is null;

-- One row per article shown or opened, with reading time normalised by length.
create or replace view public.engagement with (security_invoker = true) as
select a.id as article_id, a.source_id, a.title, a.published_at,
       i.times_shown, i.best_position,
       coalesce(r.opens, 0) as opens,
       coalesce(r.active_seconds, 0) as active_seconds,
       coalesce(r.max_scroll, 0) as max_scroll,
       least(1.5, r.active_seconds
         / nullif(coalesce(a.word_count, r.page_words) / 230.0 * 60, 0))::real as read_ratio,
       coalesce(st.vote, 0::smallint) as vote,
       coalesce(st.saved, false) as saved,
       st.dismissed_at is not null as dismissed
from public.articles a
left join (select article_id, count(*) times_shown, min(position) best_position
           from public.impressions group by 1) i on i.article_id = a.id
left join (select article_id, count(*) opens, sum(active_seconds) active_seconds,
                  max(max_scroll) max_scroll, max(page_words) page_words
           from public.reads group by 1) r on r.article_id = a.id
left join public.article_state st on st.article_id = a.id
where i.article_id is not null or r.article_id is not null or st.article_id is not null;

create or replace view public.source_health with (security_invoker = true) as
select s.id, s.name, s.active, s.last_queued_at, s.last_success_at, s.last_error,
       count(a.id) as articles, max(a.published_at) as newest_article
from public.sources s left join public.articles a on a.source_id = s.id
group by s.id;

-- ---------- Called by the ingest function ----------
create or replace function public.ingest_articles(p_source_id bigint, p_items jsonb)
returns int language plpgsql set search_path = '' as $$
declare n int;
begin
  with items as (
    select distinct on (x.url) x.*
    from jsonb_to_recordset(p_items) as x(
      url text, title text, author text, summary text, content_html text,
      image_url text, word_count int, has_full_text boolean, published_at timestamptz)
    where x.url is not null and x.title is not null
    order by x.url, x.published_at desc
  ), up as (
    insert into public.articles as a
      (source_id, url, title, author, summary, content_html, image_url,
       word_count, has_full_text, published_at)
    select p_source_id, url, title, author, summary, content_html, image_url,
           word_count, coalesce(has_full_text, false), least(published_at, now())
    from items
    on conflict (url) do update set
      title         = excluded.title,
      summary       = coalesce(excluded.summary, a.summary),
      image_url     = coalesce(excluded.image_url, a.image_url),
      content_html  = coalesce(excluded.content_html, a.content_html),
      word_count    = coalesce(excluded.word_count, a.word_count),
      has_full_text = excluded.has_full_text or a.has_full_text,
      source_id     = case when
          (select priority from public.sources where id = excluded.source_id) >
          (select priority from public.sources where id = a.source_id)
        then excluded.source_id else a.source_id end
    returning (xmax = 0) as inserted
  )
  select count(*) filter (where inserted) into n from up;
  return n;
end $$;
revoke all on function public.ingest_articles(bigint, jsonb) from public, anon, authenticated;
grant execute on function public.ingest_articles(bigint, jsonb) to service_role;

-- ---------- Row-level security ----------
alter table public.owner         enable row level security;  -- no policies: not readable from the app
alter table public.sources       enable row level security;
alter table public.articles      enable row level security;
alter table public.impressions   enable row level security;
alter table public.reads         enable row level security;
alter table public.article_state enable row level security;

drop policy if exists owner_all  on public.sources;
drop policy if exists owner_read on public.articles;
drop policy if exists owner_all  on public.impressions;
drop policy if exists owner_all  on public.reads;
drop policy if exists owner_all  on public.article_state;
create policy owner_all  on public.sources       for all    to authenticated using ((select public.is_owner())) with check ((select public.is_owner()));
create policy owner_read on public.articles      for select to authenticated using ((select public.is_owner()));
create policy owner_all  on public.impressions   for all    to authenticated using ((select public.is_owner())) with check ((select public.is_owner()));
create policy owner_all  on public.reads         for all    to authenticated using ((select public.is_owner())) with check ((select public.is_owner()));
create policy owner_all  on public.article_state for all    to authenticated using ((select public.is_owner())) with check ((select public.is_owner()));

revoke all on public.owner, public.sources, public.articles, public.impressions,
  public.reads, public.article_state, public.feed, public.engagement, public.source_health
  from anon, authenticated;
grant select, insert, update, delete on public.sources, public.impressions,
  public.reads, public.article_state to authenticated;
grant select on public.articles, public.feed, public.engagement, public.source_health to authenticated;
grant select, insert, update, delete on public.sources, public.articles, public.impressions,
  public.reads, public.article_state to service_role;

-- ---------- Your sources ----------
insert into public.sources
  (name, feed_url, site_url, kind, language, requires_login, priority, daily_cap, keep_days, poll_minutes)
values
  ('SVT Västernorrland','https://www.svt.se/nyheter/lokalt/vasternorrland/rss.xml','https://www.svt.se/nyheter/lokalt/vasternorrland/','news','sv',false,10,10,3,30),
  ('SVT Nyheter','https://www.svt.se/rss.xml','https://www.svt.se','news','sv',false,0,10,3,30),
  ('Sundsvalls Tidning','https://www.st.nu/feeds/feed.xml?via=rss-autodiscovery','https://www.st.nu','news','sv',true,5,12,3,30),
  ('The Vegan Strategist','https://tobiasleenaert.substack.com/feed','https://tobiasleenaert.substack.com','newsletter','en',false,5,null,120,360),
  ('Farm Animal Welfare','https://farmanimalwelfare.substack.com/feed','https://farmanimalwelfare.substack.com','newsletter','en',false,5,null,120,360),
  ('Bentham''s Newsletter','https://benthams.substack.com/feed','https://benthams.substack.com','newsletter','en',false,5,2,30,360)
on conflict (feed_url) do nothing;

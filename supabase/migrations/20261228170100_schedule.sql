-- Polling schedule and the shared secret between scheduler and ingest function.
-- The secret is generated inside the database and never leaves it.
create extension if not exists pg_cron;
create extension if not exists pg_net;

select vault.create_secret('https://udtgiqmdtkmxiuajnuiv.supabase.co', 'project_url')
where not exists (select 1 from vault.decrypted_secrets where name = 'project_url');
select vault.create_secret(gen_random_uuid()::text || gen_random_uuid()::text, 'ingest_secret')
where not exists (select 1 from vault.decrypted_secrets where name = 'ingest_secret');

-- The ingest function calls this to verify that a request came from the scheduler.
create or replace function public.check_ingest_secret(p_secret text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from vault.decrypted_secrets
                 where name = 'ingest_secret' and decrypted_secret = p_secret);
$$;
revoke all on function public.check_ingest_secret(text) from public, anon, authenticated;
grant execute on function public.check_ingest_secret(text) to service_role;

-- Queues one call per source that is due, so a slow or broken feed can't affect the others.
create or replace function public.queue_ingest(p_force boolean default false)
returns int language plpgsql security definer set search_path = '' as $$
declare
  s record; n int := 0; v_url text; v_secret text;
begin
  select decrypted_secret into v_url    from vault.decrypted_secrets where name = 'project_url';
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'ingest_secret';
  if v_url is null or v_secret is null then
    raise exception 'project_url or ingest_secret is missing from Vault';
  end if;
  for s in
    select id from public.sources
    where active and (p_force or last_queued_at is null
      or last_queued_at <= now() - make_interval(mins => poll_minutes) + interval '1 minute'
      -- the last attempt failed: retry after 30 minutes instead of waiting a full cycle
      or (coalesce(last_success_at, '-infinity') < last_queued_at
          and last_queued_at <= now() - interval '29 minutes'))
  loop
    perform net.http_post(
      url := v_url || '/functions/v1/ingest',
      headers := jsonb_build_object('Content-Type','application/json','x-ingest-secret',v_secret),
      body := jsonb_build_object('source_id', s.id),
      timeout_milliseconds := 60000);
    update public.sources set last_queued_at = now() where id = s.id;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.queue_ingest(boolean) from public, anon, authenticated;

select cron.schedule('newsfeed-ingest', '*/15 * * * *', 'select public.queue_ingest()');

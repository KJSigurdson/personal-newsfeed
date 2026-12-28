-- Polling schedule. Needs project_url and ingest_secret in Vault: see docs/setup.sql.
create extension if not exists pg_cron;
create extension if not exists pg_net;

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
      or last_queued_at <= now() - make_interval(mins => poll_minutes) + interval '1 minute')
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

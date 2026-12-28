-- Run once in the Supabase SQL editor after the first deploy. Contains no secrets.

-- 1. Your login. First add a user under Authentication > Users, then put its email here.
insert into public.owner select id from auth.users where email = 'YOUR-EMAIL'
on conflict do nothing;

-- 2. Project address and a random secret, stored encrypted in Vault.
select vault.create_secret('https://udtgiqmdtkmxiuajnuiv.supabase.co', 'project_url')
where not exists (select 1 from vault.decrypted_secrets where name = 'project_url');
select vault.create_secret(gen_random_uuid()::text || gen_random_uuid()::text, 'ingest_secret')
where not exists (select 1 from vault.decrypted_secrets where name = 'ingest_secret');

-- 3. Copy this value into Edge Functions > Secrets as INGEST_SECRET. Don't share it.
select decrypted_secret as ingest_secret from vault.decrypted_secrets where name = 'ingest_secret';

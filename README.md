# personal-newsfeed
Combining and prioritising different news sources (conventional media, substack, websites) into one feed with algorithmic transparency.

Private feed built from chosen sources. Supabase fetches and stores articles; an iOS app (Lovable) is the reader.

Merging to `main` deploys `supabase/migrations` and the `ingest` function through Supabase's GitHub integration (working directory `.`).

## First-time setup
1. Merge to `main` and check that Supabase's deployment succeeded. Fetching starts by itself within 15 minutes.
2. Authentication > Users > Add user. Turn off new sign-ups.
3. Run `docs/setup.sql` in the SQL editor to make that user the owner.
4. Check `select * from public.source_health;`
5. Connect Lovable to the project and paste in `docs/lovable_prompt.md`.

Never commit secrets here.

## If a source fails
- `HTTP 403`: the site blocks Supabase's servers.
- `HTTP 404`: wrong `feed_url` in `sources`.
- Nothing recorded: check the function logs. Failed sources are retried every 30 minutes.

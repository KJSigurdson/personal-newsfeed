-- Run once in the Supabase SQL editor, after adding your user under Authentication > Users.
-- Makes that user the owner. Does nothing unless there is exactly one user.
insert into public.owner
select id from auth.users where (select count(*) from auth.users) = 1
on conflict do nothing;

select count(*) as owners from public.owner;  -- should be 1

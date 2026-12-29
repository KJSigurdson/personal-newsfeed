-- iRunFar, RP Research Digest and EA Forum.
insert into public.sources
  (name, feed_url, site_url, kind, language, requires_login, priority, daily_cap, keep_days, poll_minutes)
values
  ('iRunFar','https://www.irunfar.com/feed','https://www.irunfar.com','newsletter','en',false,5,3,14,180),
  ('RP Research Digest','https://rpresearchdigest.substack.com/feed','https://rpresearchdigest.substack.com','newsletter','en',false,5,null,120,360),
  -- Only posts that reach 30 karma; lower the number in the address to see more.
  ('EA Forum','https://forum.effectivealtruism.org/feed.xml?view=frontpage-rss&karmaThreshold=30','https://forum.effectivealtruism.org','newsletter','en',false,5,4,14,180)
on conflict (feed_url) do nothing;

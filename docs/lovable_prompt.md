Build a native iOS app: a private, single-user news reader. Not a website.

It connects to my existing Supabase project. The database is already built. Do NOT create, alter or drop any tables, views, functions or policies, and do not enable Lovable Cloud. If something seems missing, ask me.

## Sign-in
Email and password, sign-in only, no sign-up screen. Keep me signed in.

## Data
Read:
- `feed` (view): id, title, author, summary, url, image_url, published_at, has_full_text, word_count, est_minutes, source_id, source_name, kind, language, requires_login, vote, saved, is_read
- `articles`: content_html, fetched by id only when I open an article
- `source_health` (view): id, name, active, last_success_at, last_error, articles, newest_article

Write:
- `impressions` (article_id, position): when a card has been at least half visible for 1 second. Insert and ignore conflicts on (article_id, day). Leave `day` out; the database sets it.
- `reads` (id, article_id, surface, opened_at, active_seconds, max_scroll, page_words): one row per time I open an article. Generate the uuid in the app and upsert on `id`.
- `article_state` (article_id, vote, saved, dismissed_at, updated_at): upsert on `article_id`, sending only the changed fields plus updated_at. vote is -1, 0 or 1.
- `sources`: insert, edit, and toggle `active`.

## Screens
1. **Feed**: `feed` ordered by published_at descending, 30 at a time, pull to refresh. Filter chips: All, News (kind = news), Newsletters (kind = newsletter), Unread. A card shows source, relative time, title, two lines of summary, est_minutes if present, and a lock icon if requires_login. Read articles are dimmed. Swipe left dismisses (sets dismissed_at, with undo). Swipe right saves.
2. **Reader**: see below. Bottom bar: thumbs up, thumbs down, save, share, open in Safari.
3. **Saved**: `article_state` where saved is true, joined to `articles` and `sources`. Do not use `feed` here, because old items leave it.
4. **Sources**: list from `source_health`, showing any last_error in red. Add a source (name, feed_url, site_url, kind: news/newsletter/org, language, requires_login), edit daily_cap, toggle active.

## Reader
Use react-native-webview for both cases:
- `has_full_text` true and `requires_login` false: surface = 'reader'. Show content_html in a clean, readable template (system serif, about 19pt, generous line height, light and dark mode), with JavaScript disabled. Links open in the in-app browser.
- Otherwise: surface = 'web'. Load `url` in the WebView with JavaScript enabled, persistent cookies and shared cookies, never incognito, so I stay signed in to news sites between sessions. Never read, store or autofill my passwords.

## Reading measurement (the most important part)
- active_seconds: add 1 each second only while the app is in the foreground, the reader is the visible screen, and I have touched or scrolled within the last 60 seconds. Opening counts as a touch.
- max_scroll: the largest (contentOffset.y + layoutMeasurement.height) / contentSize.height from the WebView's native onScroll event, clamped to 0–1. Start at 0 and record it only after my first scroll, except when the whole article fits on screen.
- page_words: for surface 'web' only, once the page has loaded, count the words in the `article` element (or `main`, or body). Send only the number, never the text.
- Save every 15 seconds, when I leave the reader, and when the app goes to the background. If offline, queue locally and retry.

## Style
Calm and text-first. No infinite scroll: finish with "You're caught up". No badges, streaks or notifications. The interface is in English; articles may be in Swedish or English.

## Test before you say it is done
Open an article, scroll halfway, wait 20 seconds, lock the phone for 30 seconds, return and close the article. The `reads` row should show about 20 active seconds, not 50, and max_scroll near the point where I stopped.

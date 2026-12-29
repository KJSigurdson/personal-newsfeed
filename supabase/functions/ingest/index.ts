// Fetches one source's RSS/Atom feed and stores its articles.
// Deploy with JWT verification OFF; access is controlled by the x-ingest-secret header.
import { createClient } from "npm:@supabase/supabase-js@2";
import { XMLParser } from "npm:fast-xml-parser@5";
import { parseHTML } from "npm:linkedom@0.18";

const MAX_BYTES = 8_000_000;
const USER_AGENT = "PersonalNewsfeed/1.0 (private single-user RSS reader)";

const parser = new XMLParser({
  ignoreAttributes: false,
  attributeNamePrefix: "@",
  textNodeName: "#text",
  cdataPropName: false,
  parseTagValue: false,
  htmlEntities: true,
  processEntities: {
    enabled: true,
    maxTotalExpansions: 200_000,
    maxExpandedLength: MAX_BYTES,
  },
});

const list = (v: any): any[] => (v == null ? [] : Array.isArray(v) ? v : [v]);
const str = (v: any): string => {
  const x = list(v)[0];
  if (x == null) return "";
  return String(typeof x === "object" ? x["#text"] ?? "" : x).trim();
};
const fragment = (html: string) =>
  parseHTML(`<!doctype html><html><body>${html}</body></html>`).document;
const toText = (html: string) =>
  (fragment(html).body.textContent ?? "").replace(/\s+/g, " ").trim();
const countWords = (t: string) => (t ? t.split(/\s+/).length : 0);

export function cleanUrl(raw: string): string | null {
  try {
    const u = new URL(raw.trim());
    if (!/^https?:$/.test(u.protocol)) return null;
    u.hash = "";
    for (const k of [...u.searchParams.keys()]) {
      if (/^(utm_.*|via|fbclid|gclid|publication_id|post_id|isFreemail)$/i.test(k)) {
        u.searchParams.delete(k);
      }
    }
    return u.toString();
  } catch {
    return null;
  }
}

export function cleanContent(html: string) {
  const doc = fragment(html);
  // Feeds cut paid posts short and end them with a "Read more" link.
  const lastLink = [...doc.querySelectorAll("a")].pop();
  const truncated = !!lastLink && /^\s*read more\s*$/i.test(lastLink.textContent ?? "");
  doc.querySelectorAll(
    "script,style,iframe,object,embed,form,input,button,link,meta,base,svg," +
      ".subscription-widget-wrap,.subscription-widget-wrap-editor,.subscription-widget",
  ).forEach((e: any) => e.remove());
  doc.querySelectorAll("*").forEach((e: any) => {
    for (const a of [...e.attributes]) {
      const bad = /^on/i.test(a.name) || a.name === "style" || a.name.startsWith("data-") ||
        (/^(href|src)$/i.test(a.name) && !/^(https?:|mailto:|#)/i.test(a.value.trim()));
      if (bad) e.removeAttribute(a.name);
    }
  });
  const words = countWords((doc.body.textContent ?? "").trim());
  return { html: doc.body.innerHTML.trim(), words, full: !truncated && words >= 150 };
}

// Forum feeds wrap each post in "Published on <date>" and a "Discuss" link.
export const stripForumWrapper = (html: string) =>
  html
    .replace(/^\s*Published on [^<]{5,60}(<br\s*\/?>\s*)+/i, "")
    .replace(/(<br\s*\/?>\s*)*<a [^>]*>\s*Discuss\s*<\/a>\s*$/i, "");

function imageOf(item: any): string | null {
  const media = [
    ...list(item["media:content"]),
    ...list(item["media:thumbnail"]),
    ...list(item.enclosure),
  ];
  for (const m of media) {
    const url = m?.["@url"];
    const type = m?.["@type"] ?? m?.["@medium"] ?? "image";
    if (url && /^https?:/.test(url) && String(type).startsWith("image")) return url;
  }
  return null;
}

export function parseFeed(xml: string, opts: { known?: Set<string>; since?: number } = {}) {
  const root = parser.parse(xml);
  const channel = root?.rss?.channel ?? root?.feed ?? root?.["rdf:RDF"];
  if (!channel) throw new Error("Response is not an RSS or Atom feed");
  const raw = list(channel.item ?? channel.entry ?? root?.["rdf:RDF"]?.item);
  const out: any[] = [];
  for (const it of raw) {
    const links = list(it.link);
    const atom = links.find((l) => l?.["@href"] && (l["@rel"] ?? "alternate") === "alternate");
    const url = cleanUrl(atom?.["@href"] ?? (str(it.link) || str(it.guid)));
    const title = toText(str(it.title));
    if (!url || !title) continue;

    const parsed = Date.parse(str(it.pubDate) || str(it.published) || str(it["dc:date"]) || str(it.updated));
    const published = Number.isNaN(parsed) ? Date.now() : parsed;
    if (opts.since && published < opts.since) continue;

    const desc = stripForumWrapper(str(it.description) || str(it.summary));
    let body = str(it["content:encoded"]) || str(it.content);
    // Some feeds (EA Forum, LessWrong) put the whole post in the description.
    if (!body && desc.length > 1500) body = desc;
    if (body && opts.known?.has(url)) continue; // already stored in full; saves CPU

    const summary = toText(desc).slice(0, 600) || null;
    const c = body ? cleanContent(body) : null;
    out.push({
      url,
      title,
      author: str(it["dc:creator"]) || str(it.author?.name ?? it.author) || null,
      summary,
      content_html: c?.html || null,
      image_url: imageOf(it),
      word_count: c?.full ? c.words : null,
      has_full_text: c?.full ?? false,
      published_at: new Date(published).toISOString(),
    });
  }
  return out;
}

function adminKey(): string {
  const keys = Deno.env.get("SUPABASE_SECRET_KEYS"); // newer projects
  if (keys) {
    try {
      const k = JSON.parse(keys);
      const v = k.default ?? Object.values(k)[0];
      if (v) return v as string;
    } catch { /* fall through */ }
  }
  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
}

const reply = (body: unknown, status = 200) => Response.json(body, { status });

export async function handler(req: Request): Promise<Response> {
  const secret = req.headers.get("x-ingest-secret");
  if (!secret) return reply({ error: "unauthorized" }, 401);
  const db = createClient(Deno.env.get("SUPABASE_URL")!, adminKey(), {
    auth: { persistSession: false },
  });
  const { data: allowed, error: e0 } = await db.rpc("check_ingest_secret", { p_secret: secret });
  if (e0) return reply({ error: "could not verify request" }, 500);
  if (allowed !== true) return reply({ error: "unauthorized" }, 401);

  const { source_id } = await req.json().catch(() => ({}));
  if (!Number.isInteger(source_id)) return reply({ error: "source_id required" }, 400);

  const { data: src, error } = await db.from("sources").select("*").eq("id", source_id).single();
  if (error) return reply({ error: error.message }, 404);

  try {
    const headers: Record<string, string> = {
      "User-Agent": USER_AGENT,
      "Accept": "application/rss+xml, application/atom+xml, application/xml;q=0.9, */*;q=0.5",
    };
    if (src.etag) headers["If-None-Match"] = src.etag;
    if (src.last_modified) headers["If-Modified-Since"] = src.last_modified;

    const res = await fetch(src.feed_url, { headers, signal: AbortSignal.timeout(20_000) });
    let added = 0;
    const patch: Record<string, unknown> = {
      last_success_at: new Date().toISOString(),
      last_error: null,
    };
    if (res.status !== 304) {
      if (!res.ok) throw new Error(`Feed returned HTTP ${res.status}`);
      const xml = await res.text();
      if (xml.length > MAX_BYTES) throw new Error("Feed is too large");

      const { data: seen, error: e1 } = await db.from("articles").select("url")
        .eq("source_id", src.id).eq("has_full_text", true)
        .order("published_at", { ascending: false }).limit(500);
      if (e1) throw new Error(e1.message);

      const items = parseFeed(xml, {
        known: new Set((seen ?? []).map((r: any) => r.url)),
        since: Date.now() - src.keep_days * 86_400_000,
      });
      if (items.length) {
        const { data, error: e2 } = await db.rpc("ingest_articles", {
          p_source_id: src.id,
          p_items: items,
        });
        if (e2) throw new Error(e2.message);
        added = data ?? 0;
      }
      patch.etag = res.headers.get("etag");
      patch.last_modified = res.headers.get("last-modified");
    }
    const { error: e3 } = await db.from("sources").update(patch).eq("id", src.id);
    if (e3) throw new Error(e3.message);
    return reply({ source: src.name, status: res.status, added });
  } catch (e) {
    const message = e instanceof Error ? e.message : String(e);
    await db.from("sources").update({ last_error: message.slice(0, 500) }).eq("id", src.id);
    return reply({ source: src.name, error: message }, 502);
  }
}

if (import.meta.main) Deno.serve(handler);

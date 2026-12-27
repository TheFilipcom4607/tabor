// TABOR's live-feed proxy. Phones ask here instead of api.um.warszawa.pl, so the city key
// stays a Worker secret instead of shipping inside the app, and every phone near one
// Cloudflare location shares a single upstream call every few seconds.
//
//   GET /v1/vehicles?type=1   buses
//   GET /v1/vehicles?type=2   trams
//   GET /v1/trips             Warsaw trip details for HUNT (trips.js)
//   GET /v1/routes            every line's street shapes and stops (routes.js)
//   PUT /v1/routes            the daily upload of those, from the GitHub Action
//   GET /v1/gtfs              ZTM's GTFS zip, passed through for that Action
//   GET /v1/pojazdy           the city's vehicle list, passed through for the fleet Action
//   GET /v1/fleet/5221        what a vehicle is (model, year, specs), for other projects (lookup.js)
//   GET /v1/master            one keyed bundle for Filip's other projects (master.js)
//   POST/DELETE /v1/track     a phone following a vehicle on its Lock Screen (track.js)
//   GET /v1/remarks/bus/5869  czynaczas.pl's remark on one vehicle (czynaczas.js)
//   PUT /v1/czynaczas         the nightly upload of those remarks, from the fleet Action
//   GET /v1/czynaczas/partner czynaczas.pl's partner API, passed through for the fleet Action
//   GET/PUT /v1/czynaczas/vehicles  his brand, model and year per vehicle, for the Actions only
//   GET /v1/bots                the cron's dispatches and each vehicle's last day on the feed (token-gated)
//   POST /v1/site-bots          AI bot visits to zlaptabor.app / thefilip.com, from site's proxy.ts (token-gated)
//   cron at :23 every hour      starts the repo's GitHub Actions on time, notes who ran (bots.js)
//
// The vehicles body is the old service's shape, {"result": [...]}, whichever service
// answered, so the app parses it exactly as before.

import { fetchFeed } from './city.js';
import { lookup } from './lookup.js';
import { getMaster } from './master.js';
import { getGtfs, getPojazdy, getRoutes, putRoutes } from './routes.js';
import { czynaczasVehicles, getCzynaczasMeta, getCzynaczasPartner, getRemark, putCzynaczas } from './czynaczas.js';
import { getBots, startBots } from './bots.js';
import { count, logBot } from './stats.js';
import { handleTrack } from './track.js';

export { Tracker } from './track.js';

// The city moves vehicles every ~10 s, but each vehicle on its own clock, so any copy held
// here only adds to how old a position is when it reaches the map. A few seconds still lets
// every phone near one Cloudflare location share a single upstream call.
const FRESH_SECONDS = 3;
// When the city stumbles (it drops calls under load), a copy this old still beats nothing;
// the app ignores positions older than a few minutes anyway.
const FALLBACK_SECONDS = 120;
// After both services fail, answer from the fallback copy for a while instead of making
// every phone wait out the timeouts again.
const DOWN_SECONDS = 15;

// Browsers on other sites may read the public feeds. The token-gated and app-only endpoints
// get no CORS headers, so a web page can't call them.
const PUBLIC = ['/v1/vehicles', '/v1/routes'];
const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, OPTIONS',
  'Access-Control-Allow-Headers': 'If-None-Match',
  'Access-Control-Expose-Headers': 'ETag, X-Tabor-Cache, X-Tabor-Feed',
  'Access-Control-Max-Age': '86400',
};

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    const fleet = url.pathname === '/v1/fleet' || url.pathname.startsWith('/v1/fleet/');
    if (!fleet && !PUBLIC.includes(url.pathname)) return handle(request, env, ctx, url);
    // A browser asks first before a GET carrying If-None-Match. Nothing goes upstream, so it
    // doesn't count against the limit.
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
    // Before the app's limit, under its own: lookups mustn't use up a phone's polls.
    if (fleet) return withCors(await lookup(request, env, url));
    const res = await handle(request, env, ctx, url);
    // Cloudflare can ignore a version override while a deployment propagates.
    if (request.headers.get('User-Agent') === 'tabor-monitor/1') res.headers.set('X-Tabor-Version', env.VERSION.id);
    return withCors(res);
  },

  // The repo's GitHub Actions, started on time (bots.js).
  async scheduled(event, env, ctx) {
    ctx.waitUntil(startBots(event, env));
  },
};

async function handle(request, env, ctx, url) {
  // Token-gated server-to-server log from Vercel: checked before the phone per-IP limit so
  // shared Vercel edge IPs can't trip it.
  if (url.pathname === '/v1/site-bots') return logBot(request, env);
  const remarks = url.pathname.startsWith('/v1/remarks/');
  if (!remarks && !['/v1/vehicles', '/v1/trips', '/v1/routes', '/v1/gtfs', '/v1/pojazdy', '/v1/track', '/v1/czynaczas', '/v1/czynaczas/meta', '/v1/czynaczas/partner', '/v1/czynaczas/vehicles', '/v1/master', '/v1/bots'].includes(url.pathname)) return json({ result: 'Not found' }, 404);

  // HUNT polls both feeds about every 10 s and trip details every 20 s. Leave room for
  // several phones behind one carrier NAT.
  const ip = request.headers.get('CF-Connecting-IP') ?? 'unknown';
  const { success } = await env.PER_IP.limit({ key: ip });
  if (!success) return json({ result: 'Too many requests' }, 429);

  if (request.method === 'GET' && url.pathname === '/v1/vehicles' && url.searchParams.get('type') === '2') count(request, env, ctx, 'feed');
  else if (request.method === 'GET' && url.pathname === '/v1/routes') count(request, env, ctx, 'routes');
  else if (request.method === 'POST' && url.pathname === '/v1/track') count(request, env, ctx, 'track');

  if (url.pathname === '/v1/track') return handleTrack(request, env);
  if (url.pathname === '/v1/master') return getMaster(request, env);
  if (remarks) return getRemark(request, env, url);
  if (url.pathname === '/v1/czynaczas') return request.method === 'PUT' ? putCzynaczas(request, env) : json({ result: 'PUT only' }, 405);
  if (url.pathname === '/v1/czynaczas/vehicles') return czynaczasVehicles(request, env);
  if (url.pathname === '/v1/bots') return getBots(request, env);
  if (url.pathname === '/v1/czynaczas/meta') return request.method === 'GET' ? getCzynaczasMeta(request, env) : json({ result: 'GET only' }, 405);
  if (url.pathname === '/v1/czynaczas/partner') return request.method === 'GET' ? getCzynaczasPartner(request, env) : json({ result: 'GET only' }, 405);
  if (url.pathname === '/v1/gtfs') return request.method === 'GET' ? getGtfs(request, env) : json({ result: 'GET only' }, 405);
  if (url.pathname === '/v1/pojazdy') return request.method === 'GET' ? getPojazdy(request, env) : json({ result: 'GET only' }, 405);
  if (url.pathname === '/v1/routes') {
    if (request.method === 'GET') return getRoutes(request, env);
    if (request.method === 'PUT') return putRoutes(request, env);
    return json({ result: 'GET or PUT only' }, 405);
  }
  if (request.method !== 'GET') return json({ result: 'GET only' }, 405);
  // A separate instance from Live Activities. A trip refresh never blocks their alarms.
  if (url.pathname === '/v1/trips') return env.TRACKER.getByName('warsaw-trips').trips();
  const type = url.searchParams.get('type');
  if (type !== '1' && type !== '2') return json({ result: 'type must be 1 (buses) or 2 (trams)' }, 400);

  const cache = caches.default;
  // deploy.mjs asks one version by its id, and it answers from a copy of its own: a broken new
  // version would pass on what the old one had just cached, or make the old one look down too.
  const own = url.searchParams.get('probe') === env.VERSION.id ? `/${env.VERSION.id}` : '';
  const goodKey = new Request(`https://cache.tabor/good/${type}${own}`);
  const downKey = new Request(`https://cache.tabor/down/${type}${own}`);

  // Keep one copy through both windows. Look it up again on failure in case it
  // expired or another request refreshed it while we waited for the city.
  const last = await cache.match(goodKey);
  const saved = Number(last?.headers.get('X-Tabor-Saved'));
  if (last && Date.now() - saved < FRESH_SECONDS * 1000) return reply(last.body, 'HIT');
  // A failed cleanup of the old stream shouldn't interrupt the refresh.
  last?.body?.cancel().catch(() => {});

  const down = await cache.match(downKey);
  const feed = down ? null : await fetchFeed(type, env);
  if (feed) {
    const { body, source } = feed;
    const copy = cached(body, FALLBACK_SECONDS);
    copy.headers.set('X-Tabor-Saved', String(Date.now()));
    ctx.waitUntil(cache.put(goodKey, copy));
    // Which city service answered, for the logs: once it's always 'dane', the old key can go.
    console.log(`type ${type} from ${source}`);
    return reply(body, `MISS ${source}`);
  }
  if (!down) {
    console.log(`type ${type}: the city didn't answer`);
    ctx.waitUntil(cache.put(downKey, cached('{}', DOWN_SECONDS)));
  }
  const stale = await cache.match(goodKey);
  if (stale) return reply(stale.body, 'STALE');
  return json({ result: "The city's feed didn't answer" }, 502);
}

// Every response here is built by this Worker, so its headers can be changed in place. A new
// Response around the body would gzip the already gzipped routes again.
function withCors(res) {
  for (const [name, value] of Object.entries(CORS)) res.headers.set(name, value);
  return res;
}

function cached(body, seconds) {
  return new Response(body, { headers: { 'Content-Type': 'application/json', 'Cache-Control': `max-age=${seconds}` } });
}

// Cloudflare gzips JSON on the way out; the city's own responses aren't compressed. A cached
// copy goes out as a stream, so the Worker never reads its ~140 KB into a string.
function reply(body, cache) {
  return new Response(body, {
    headers: { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Tabor-Cache': cache },
  });
}

function json(obj, status) {
  return new Response(JSON.stringify(obj), { status, headers: { 'Content-Type': 'application/json; charset=utf-8' } });
}

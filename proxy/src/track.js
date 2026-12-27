// Live Activities (#42): a phone follows one vehicle that's coming its way, on the Lock Screen
// and in the Dynamic Island, until it reaches the phone's stop, turns off, drops off the feed
// or gets caught. The app can't poll once the phone is locked, so this does it and pushes.
//
//   POST   /v1/track   start following, or a new push token for one already followed
//   DELETE /v1/track   stop (the app caught it, or the activity was dismissed)
//
// The app sends the stretch of route from the vehicle to the phone, so all this does each
// tick is find the vehicle in the feed and place it on that stretch: no routes.json here.
// One Durable Object holds every follow and polls the city once a tick for all of them.

import { TripCache } from './trips.js';
import { DurableObject } from 'cloudflare:workers';
import { decodePolyline, findVehicle, geometry, project } from './trackgeo.js';

const BUNDLE = 'com.filipmanikowski.tabor';
const FEED = 'https://taborapi.thefilip.com/v1/vehicles';
const TICK_MS = 10_000;
const MAX_FOLLOWS = 300;
// Nothing a phone waits on takes this long; it also caps what one forgotten follow costs.
const MAX_MS = 45 * 60_000;
// Gone from the feed (or reporting the same old fix) this long: lost.
const LOST_MS = 4 * 60_000;
// A fix older than this isn't where the vehicle is.
const STALE_FIX_S = 180;
// This far off the stretch, twice running: it has turned off.
const OFF_ROUTE_M = 120;
// This close to your stop counts as there; this far past it, gone by.
const HERE_M = 30;
const PASSED_M = 150;
// Smaller moves than this aren't worth a push.
const MOVE_M = 25;
// Ended activities stay on the Lock Screen this long.
const DISMISS_S = 10 * 60;
// Longer than the proxy's own two tries at the city; and long for Apple, which answers at once.
const FEED_TIMEOUT_MS = 12_000;
const PUSH_TIMEOUT_MS = 5_000;
// An activity's last push is tried this many times: it's all that ends it on the Lock Screen.
const END_TRIES = 6;
// A sign-up is about 6 KB, for the longest route in the city.
const MAX_BODY = 40_000;
const MAX_PATH = 10_000;

/// The feed as the proxy serves it. This object lives wherever Cloudflare put it (Vienna, the
/// first time), and the city drops calls from abroad; the proxy itself runs in Warsaw.
async function feed(type) {
  try {
    const res = await fetch(`${FEED}?type=${type}`, { headers: { 'User-Agent': 'tabor-tracker/1' }, signal: AbortSignal.timeout(FEED_TIMEOUT_MS) });
    return res.ok ? await res.text() : null;
  } catch {
    return null;
  }
}

export async function handleTrack(request, env) {
  return env.TRACKER.get(env.TRACKER.idFromName('all')).fetch(request);
}

export class Tracker extends DurableObject {
  trips() {
    this.tripCache ??= new TripCache();
    return this.tripCache.get(this.ctx.storage);
  }

  async fetch(request) {
    let body;
    try {
      const text = await request.text();
      if (text.length > MAX_BODY) return json({ result: 'Too long' }, 413);
      body = JSON.parse(text);
    } catch {
      return json({ result: 'Expected JSON' }, 400);
    }
    if (typeof body?.id !== 'string' || !/^[A-Za-z0-9-]{1,64}$/.test(body.id)) return json({ result: 'Bad id' }, 400);
    const key = `f:${body.id}`;

    if (request.method === 'DELETE') {
      await this.ctx.storage.delete(key);
      return json({ result: 'ok' }, 200);
    }
    if (request.method !== 'POST') return json({ result: 'POST or DELETE only' }, 405);

    const token = String(body.token ?? '');
    if (!/^[0-9a-f]{32,512}$/.test(token)) return json({ result: 'Bad token' }, 400);
    const old = await this.ctx.storage.get(key);
    if (old) {
      // iOS hands out a new token now and then: same follow, new address.
      await this.ctx.storage.put(key, { ...old, token });
      return json({ result: 'ok' }, 200);
    }

    const count = (await this.ctx.storage.list({ prefix: 'f:', limit: MAX_FOLLOWS })).size;
    if (count >= MAX_FOLLOWS) return json({ result: 'Too many followed' }, 503);
    const follow = parseFollow(body, token);
    if (typeof follow === 'string') return json({ result: follow }, 400);
    await this.ctx.storage.put(key, follow);
    // An alarm already due within a tick will do; one further off is a failed alarm's retry,
    // backing off, which would leave this follow waiting.
    const due = await this.ctx.storage.getAlarm();
    if (!due || due > Date.now() + TICK_MS) await this.ctx.storage.setAlarm(Date.now() + 1000);
    return json({ result: 'ok' }, 200);
  }

  async alarm() {
    const follows = await this.ctx.storage.list({ prefix: 'f:' });
    if (follows.size === 0) return;
    // Rescheduled first, so a slow city or a throw doesn't stop the loop.
    await this.ctx.storage.setAlarm(Date.now() + TICK_MS);

    const feeds = {};
    await Promise.all([...new Set([...follows.values()].map((f) => f.type))].map(async (type) => {
      feeds[type] = await feed(type);
    }));
    const now = Date.now();
    const warsawNow = warsawClock(now);
    // Signed once up front, or every push below would sign its own.
    await providerToken(this.env).catch((e) => console.log(`track: ${e}`));
    // All at once, so one push that hangs doesn't hold up everybody else's.
    await Promise.all([...follows].map(async ([key, f]) => {
      let next = f;
      try {
        next = await this.tick(f, feeds[f.type], now, warsawNow);
      } catch (e) {
        // One bad follow mustn't stop the others; it ends on its own time limit.
        console.log(`track ${f.number}: ${e}`);
      }
      // The pushes above wait on Apple, and the phone can write meanwhile. A follow it deleted
      // (caught, or dismissed) stays deleted, rather than coming back and being pushed to for
      // up to MAX_MS. One it gave a new token keeps that token, and is worked out again next
      // tick from where it stood: whatever this tick sent went to the old address.
      const stored = await this.ctx.storage.get(key);
      if (!stored) return;
      if (stored.token !== f.token) await this.ctx.storage.put(key, { ...f, token: stored.token });
      else if (next) await this.ctx.storage.put(key, next);
      else await this.ctx.storage.delete(key);
    }));
  }

  /// One follow, one tick: the follow as it is now, or null when it's over.
  async tick(f, feed, now, warsawNow) {
    if (f.ending) return this.end(f, f.ending.phase, f.ending.along);
    if (now - f.started > MAX_MS) return this.end(f, 'ended');

    const row = feed && findVehicle(feed, f.number);
    // A row can come without a position, which would read as a place in the Gulf of Guinea.
    const fresh = row && row.Lat > 0 && row.Lon > 0 && fixAge(row.Time, warsawNow) <= STALE_FIX_S;
    if (!fresh) console.log(`track ${f.number}: ${row ? `fix ${row.Time} (${row.Lat}, ${row.Lon}) no use` : 'not in the feed'}`);
    if (!fresh) {
      // A city hiccup leaves everything as it was; only a long silence ends it.
      const missing = f.missingSince ?? now;
      if (now - missing > LOST_MS) return this.end(f, 'lost');
      return { ...f, missingSince: missing };
    }

    const route = geometry(f);
    // The app places it a little ahead of its fix, so the first one may be behind the start.
    const back = f.along == null ? -Infinity : f.along - 100;
    const from = f.along ?? f.startAlong ?? Infinity;
    const within = (ahead) => project(route, [Number(row.Lat), Number(row.Lon)], [back, from + ahead]);
    // A street it comes back along later can fit a metre better: the stretch just ahead goes first.
    const near = within(700);
    const fit = near?.offset <= 40 ? near : within(2500);
    if (!fit || fit.offset > OFF_ROUTE_M) {
      console.log(`track ${f.number}: ${fit ? Math.round(fit.offset) : '?'} m off the route`);
      const off = (f.off ?? 0) + 1;
      if (off >= 2) return this.end(f, 'turnedOff');
      return { ...f, off, missingSince: null };
    }
    // GPS wobbles backwards at stops; the vehicle doesn't.
    const along = Math.max(fit.along, f.along ?? -Infinity);
    const distance = f.targetAlong - along;
    if (distance < -PASSED_M) return this.end(f, 'passed', along);

    const state = content(f, along);
    const last = f.sent;
    const changed = !last || last.phase !== state.phase || last.stops !== state.stops || Math.abs(last.distance - state.distance) >= MOVE_M;
    const next = { ...f, along, off: 0, missingSince: null };
    if (!changed) return next;

    const arrived = state.phase === 'here' && last?.phase !== 'here';
    const sent = await this.push(f, {
      aps: {
        timestamp: Math.floor(now / 1000),
        event: 'update',
        'content-state': state,
        'stale-date': Math.floor(now / 1000) + 90,
        ...(arrived ? { alert: arrivalAlert(f) } : {}),
      },
    });
    if (sent === 'gone') return null;
    // Only what reached Apple counts as shown. A push that failed is sent again next tick:
    // otherwise an arrival that didn't get through was never said, the vehicle standing at
    // your stop being no change from what was "sent".
    return sent === 'ok' ? { ...next, sent: state } : next;
  }

  async end(f, phase, along = f.along) {
    const now = Math.floor(Date.now() / 1000);
    const sent = await this.push(f, {
      aps: {
        timestamp: now,
        event: 'end',
        'content-state': { ...content(f, along ?? f.startAlong ?? 0), phase },
        'dismissal-date': now + DISMISS_S,
      },
    });
    const tries = (f.ending?.tries ?? 0) + 1;
    return sent === 'failed' && tries < END_TRIES ? { ...f, ending: { phase, along, tries } } : null;
  }

  async push(f, payload) {
    const host = f.sandbox ? 'api.sandbox.push.apple.com' : 'api.push.apple.com';
    try {
      const res = await fetch(`https://${host}/3/device/${f.token}`, {
        method: 'POST',
        headers: {
          authorization: `bearer ${await providerToken(this.env)}`,
          'apns-topic': `${BUNDLE}.push-type.liveactivity`,
          'apns-push-type': 'liveactivity',
          'apns-priority': '10',
        },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(PUSH_TIMEOUT_MS),
      });
      if (res.ok) {
        const st = payload.aps['content-state'];
        console.log(`track ${f.number}: ${payload.aps.event} ${st.phase} ${st.distance} m, ${st.stops} stops`);
        return 'ok';
      }
      const text = await res.text();
      console.log(`track ${f.number}: APNs ${res.status} ${text}`);
      // The activity was dismissed, or the app deleted: nobody to tell any more.
      if (res.status === 410 || /BadDeviceToken|ExpiredToken|DeviceTokenNotForTopic/.test(text)) return 'gone';
    } catch (e) {
      console.log(`track ${f.number}: APNs ${e}`);
    }
    return 'failed';
  }
}

// MARK: - Follows

function parseFollow(b, token) {
  if (b.type !== '1' && b.type !== '2') return 'type must be 1 or 2';
  if (!/^\d{1,6}$/.test(String(b.number ?? ''))) return 'Bad number';
  if (typeof b.path !== 'string' || b.path.length < 4 || b.path.length > MAX_PATH) return 'Bad path';
  if (!Array.isArray(b.stops) || b.stops.length > 150) return 'Bad stops';
  if (decodePolyline(b.path).length < 2) return 'Bad path';
  const route = geometry({ path: b.path });
  // `a` is how far along the path the app has it (builds since 1.10.3). A route that comes back
  // along the same street passes it twice, and only the app knows which time is meant.
  const place = (p) => project(route, [Number(p.lat), Number(p.lon)], Number.isFinite(p.a) ? [p.a - 100, p.a + 100] : undefined);
  const target = b.target && place(b.target);
  if (!target) return 'Bad target';
  const stops = b.stops
    .filter((s) => typeof s?.n === 'string' && s.n.length <= 80)
    .map((s) => ({ n: s.n, along: place(s)?.along ?? -1 }))
    .filter((s) => s.along >= 0)
    .sort((x, y) => x.along - y.along);
  return {
    token,
    sandbox: b.sandbox === true,
    lang: b.lang === 'pl' ? 'pl' : 'en',
    type: b.type,
    number: String(b.number),
    path: b.path,
    stops,
    target: typeof b.target.n === 'string' ? b.target.n.slice(0, 80) : null,
    targetAlong: target.along,
    startDistance: Math.max(1, Number(b.distance) || 1),
    started: Date.now(),
    startAlong: Number.isFinite(b.start) ? b.start : null,
    along: null,
    off: 0,
    missingSince: null,
    sent: null,
  };
}

/// What the Live Activity shows; the keys are the Swift ContentState's.
function content(f, along) {
  const distance = Math.round(f.targetAlong - along);
  return {
    phase: distance <= HERE_M ? 'here' : 'coming',
    distance: Math.max(0, distance),
    stops: f.stops.filter((s) => s.along > along + 15 && s.along <= f.targetAlong + 1).length,
    at: f.stops.filter((s) => s.along <= along + 15).at(-1)?.n ?? null,
    progress: Math.min(1, Math.max(0, 1 - distance / f.startDistance)),
  };
}

function arrivalAlert(f) {
  // Empty, not missing, when there's no stop near you: the app sends the name either way.
  const where = f.target || (f.lang === 'pl' ? 'twój przystanek' : 'your stop');
  return f.lang === 'pl'
    ? { title: `#${f.number} jest przy Tobie`, body: `${where} · aparat w dłoń` }
    : { title: `#${f.number} is at your stop`, body: `${where} · get the camera out` };
}

/// Seconds since a fix. For an hour in October, one from before the clocks went back reads as up
/// to an hour ahead. (No vehicle's own clock is a minute fast.)
function fixAge(time, warsawNow) {
  const age = (warsawNow - Date.parse(`${String(time).replace(' ', 'T')}Z`)) / 1000;
  return age < -60 ? age + 3600 : age;
}

/// Warsaw's wall clock as if it were UTC, to compare with the feed's zoneless times.
function warsawClock(ms) {
  const s = new Intl.DateTimeFormat('sv-SE', {
    timeZone: 'Europe/Warsaw', year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false,
  }).format(new Date(ms));
  return Date.parse(`${s.replace(' ', 'T')}Z`);
}

// MARK: - APNs provider token

let cachedToken = null;

/// A signed JWT for APNs, reused for 40 minutes (Apple wants a new one at least hourly and
/// refuses ones made more often than every 20).
async function providerToken(env) {
  const now = Math.floor(Date.now() / 1000);
  if (cachedToken && now - cachedToken.iat < 40 * 60) return cachedToken.jwt;
  const b64url = (bytes) => btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  const enc = (obj) => b64url(new TextEncoder().encode(JSON.stringify(obj)));
  const head = `${enc({ alg: 'ES256', kid: env.APNS_KEY_ID })}.${enc({ iss: env.APNS_TEAM_ID, iat: now })}`;
  const pem = env.APNS_KEY.replace(/-----[^-]+-----/g, '').replace(/\s+/g, '');
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey('pkcs8', der, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, new TextEncoder().encode(head));
  cachedToken = { jwt: `${head}.${b64url(sig)}`, iat: now };
  return cachedToken.jwt;
}

function json(obj, status) {
  return new Response(JSON.stringify(obj), { status, headers: { 'Content-Type': 'application/json; charset=utf-8' } });
}

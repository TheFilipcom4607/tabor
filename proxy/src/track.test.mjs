// node src/track.test.mjs
// The Durable Object with its storage, the feed and Apple's push servers faked, for what
// can't be seen without them: the phone writing while a tick is still pushing.
import assert from 'node:assert/strict';
import { webcrypto } from 'node:crypto';
import { register } from 'node:module';

// Node has no 'cloudflare:workers': hand track.js a bare DurableObject to extend.
const base = 'export class DurableObject { constructor(ctx, env) { this.ctx = ctx; this.env = env; } }';
register(`data:text/javascript,${encodeURIComponent(`
  export async function resolve(specifier, context, next) {
    return specifier === 'cloudflare:workers'
      ? { url: 'data:text/javascript,${encodeURIComponent(base)}', shortCircuit: true }
      : next(specifier, context);
  }`)}`);
const { Tracker } = await import('./track.js');

function encode(points) {
  let out = '', pLat = 0, pLon = 0;
  const put = (d) => { let v = d < 0 ? ~(d << 1) : d << 1; while (v >= 0x20) { out += String.fromCharCode((0x20 | (v & 0x1f)) + 63); v >>= 5; } out += String.fromCharCode(v + 63); };
  for (const [lat, lon] of points) { const a = Math.round(lat * 1e5), b = Math.round(lon * 1e5); put(a - pLat); put(b - pLon); pLat = a; pLon = b; }
  return out;
}

function storage() {
  const rows = new Map();
  let alarm = null;
  return {
    rows,
    async get(k) { return rows.get(k); },
    async put(k, v) { rows.set(k, structuredClone(v)); },
    async delete(k) { rows.delete(k); },
    async list({ prefix }) { return new Map([...rows].filter(([k]) => k.startsWith(prefix)).map(([k, v]) => [k, structuredClone(v)])); },
    async getAlarm() { return alarm; },
    async setAlarm(t) { alarm = t; },
  };
}

// A throwaway key in the .p8's shape, so the provider token signs.
const pair = await webcrypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign']);
const pkcs8 = Buffer.from(await webcrypto.subtle.exportKey('pkcs8', pair.privateKey)).toString('base64');
const env = { APNS_KEY: `-----BEGIN PRIVATE KEY-----\n${pkcs8}\n-----END PRIVATE KEY-----`, APNS_KEY_ID: 'K', APNS_TEAM_ID: 'T' };

// Bus 1998 on a straight street east along 52.23, reporting now; your stop 1.3 km along it.
const warsaw = (d) => new Intl.DateTimeFormat('sv-SE', { timeZone: 'Europe/Warsaw', dateStyle: 'short', timeStyle: 'medium' }).format(d);
const state = { lon: 21.001, lat: 52.23, time: null, pushes: [], status: 200, meanwhile: null, hang: null };
globalThis.fetch = async (url, init) => {
  if (String(url).includes('/v1/vehicles')) {
    return new Response(JSON.stringify({ result: [{ VehicleNumber: '1998', Lat: state.lat, Lon: state.lon, Time: state.time ?? warsaw(new Date()), Lines: '164' }] }));
  }
  const token = String(url).split('/').pop();
  state.pushes.push({ token, aps: JSON.parse(init.body).aps });
  if (token === state.hang) await new Promise((_, no) => init.signal?.addEventListener('abort', () => no(init.signal.reason)));
  const meanwhile = state.meanwhile;
  state.meanwhile = null;
  await meanwhile?.();
  return new Response(state.status === 200 ? '' : '{"reason":"TooManyRequests"}', { status: state.status });
};
console.log = () => {};

const A = 'a'.repeat(64), B = 'b'.repeat(64);
const follow = {
  id: 'abc', token: A, type: '1', number: '1998', distance: 1300,
  path: encode(Array.from({ length: 61 }, (_, i) => [52.23, 21.0 + i * 0.0005])),
  stops: [{ n: 'Syta', lat: 52.23, lon: 21.01 }, { n: 'Vogla', lat: 52.23, lon: 21.02 }],
  target: { n: 'Vogla', lat: 52.23, lon: 21.02 },
};
const call = (tracker, body, method = 'POST') => tracker.fetch(new Request('https://x/v1/track', { method, body: JSON.stringify(body) }));
const fresh = async (body = follow) => {
  Object.assign(state, { lon: 21.001, lat: 52.23, time: null, pushes: [], status: 200, meanwhile: null, hang: null });
  const store = storage(), tracker = new Tracker({ storage: store }, env);
  assert.equal((await call(tracker, body)).status, 200);
  return { store, tracker };
};

// Caught (or dismissed) while a tick was pushing: it stays gone, rather than being written back.
{
  const { store, tracker } = await fresh();
  state.meanwhile = () => call(tracker, { id: 'abc' }, 'DELETE');
  await tracker.alarm();
  assert.equal(store.rows.has('f:abc'), false);
}

// A new token while a tick was pushing: kept, and the next tick says it all again to that one.
{
  const { store, tracker } = await fresh();
  state.meanwhile = () => call(tracker, { id: 'abc', token: B });
  await tracker.alarm();
  assert.equal(store.rows.get('f:abc').token, B);
  assert.equal(store.rows.get('f:abc').sent, null);
  await tracker.alarm();
  assert.equal(state.pushes.at(-1).token, B);
  assert.equal(store.rows.get('f:abc').sent.phase, 'coming');
}

// No stop near you: the app sends an empty name, and the alert still says where.
{
  const { tracker } = await fresh({ ...follow, target: { ...follow.target, n: '' }, lang: 'pl' });
  state.lon = 21.0199;
  await tracker.alarm();
  assert.equal(state.pushes.at(-1).aps.alert.body, 'twój przystanek · aparat w dłoń');
}

// Apple turning a push down doesn't count as sent: the arrival, alert and all, goes again.
{
  const { store, tracker } = await fresh();
  await tracker.alarm();
  Object.assign(state, { lon: 21.0199, status: 429 });
  await tracker.alarm();
  assert.equal(state.pushes.at(-1).aps['content-state'].phase, 'here');
  assert.equal(store.rows.get('f:abc').sent.phase, 'coming');
  state.status = 200;
  await tracker.alarm();
  assert.ok(state.pushes.at(-1).aps.alert);
  assert.equal(store.rows.get('f:abc').sent.phase, 'here');
  // Once it's through, standing at the stop is nothing new.
  const sent = state.pushes.length;
  await tracker.alarm();
  assert.equal(state.pushes.length, sent);
}

// A push that hangs is given up on, and holds up nobody else's.
{
  const { store, tracker } = await fresh();
  assert.equal((await call(tracker, { ...follow, id: 'other', token: B })).status, 200);
  state.hang = A;
  const real = AbortSignal.timeout;
  AbortSignal.timeout = () => real.call(AbortSignal, 50);
  // Node lets go of a timeout nobody else waits for.
  const alive = setTimeout(() => {}, 5000);
  await tracker.alarm();
  clearTimeout(alive);
  AbortSignal.timeout = real;
  assert.equal(store.rows.get('f:abc').sent, null);
  assert.equal(store.rows.get('f:other').sent.phase, 'coming');
}

// The last push is all that ends the activity on the Lock Screen: refused, it goes again, a few times.
{
  const { store, tracker } = await fresh();
  await tracker.alarm();
  Object.assign(state, { lon: 21.0235, status: 429 });
  await tracker.alarm();
  assert.equal(state.pushes.at(-1).aps['content-state'].phase, 'passed');
  assert.ok(store.rows.has('f:abc'));
  state.status = 200;
  await tracker.alarm();
  assert.deepEqual([state.pushes.at(-1).aps.event, state.pushes.at(-1).aps['content-state'].phase], ['end', 'passed']);
  assert.equal(store.rows.size, 0);

  const again = await fresh();
  Object.assign(state, { lon: 21.0235, status: 500 });
  for (let i = 0; i < 10; i++) await again.tracker.alarm();
  assert.equal(state.pushes.length, 6);
  assert.equal(again.store.rows.size, 0);
}

// Rows without a position are the city's hiccup, not a vehicle that turned off.
{
  const { store, tracker } = await fresh();
  Object.assign(state, { lat: null, lon: null });
  for (let i = 0; i < 3; i++) await tracker.alarm();
  assert.equal(state.pushes.length, 0);
  assert.ok(store.rows.get('f:abc').missingSince);
}

// October's repeated hour. 31 Oct 2027, 02:05 the second time round (01:05 UTC).
{
  const { store, tracker } = await fresh();
  const real = Date.now;
  Date.now = () => Date.parse('2027-10-31T01:05:00Z');
  store.rows.get('f:abc').started = Date.now();
  state.time = '2027-10-31 02:04:50';
  await tracker.alarm();
  assert.equal(state.pushes.length, 1);
  // Silent since 02:55 the first time round: ten minutes, not fifty in the future.
  state.time = '2027-10-31 02:55:00';
  await tracker.alarm();
  assert.ok(store.rows.get('f:abc').missingSince);
  Date.now = real;
}

// Out along a street and back on its other side, 4 m apart, with your stop on the way back.
{
  const out = Array.from({ length: 41 }, (_, i) => [52.23, 21.0 + i * 0.0005]);
  const loop = { ...follow, distance: 2050, path: encode([...out, ...out.toReversed().map(([, lon]) => [52.23004, lon])]),
    stops: [{ n: 'Tam', lat: 52.23, lon: 21.01, a: 681 }, { n: 'Z powrotem', lat: 52.23, lon: 21.01, a: 2050 }],
    target: { n: 'Z powrotem', lat: 52.23, lon: 21.01, a: 2050 } };
  const { store, tracker } = await fresh({ ...loop, start: 68 });
  const row = store.rows.get('f:abc');
  assert.ok(Math.abs(row.targetAlong - 2050) < 10, row.targetAlong);
  assert.deepEqual(row.stops.map((s) => s.n), ['Tam', 'Z powrotem']);
  // A fix nearer the far side is still on its way out.
  Object.assign(state, { lat: 52.23003, lon: 21.003 });
  await tracker.alarm();
  assert.ok(Math.abs(store.rows.get('f:abc').along - 205) < 10, store.rows.get('f:abc').along);
  assert.equal(state.pushes.at(-1).aps['content-state'].stops, 2);
  // Apps from before 1.10.3 send neither, and still work.
  const older = await fresh({ ...loop, stops: loop.stops.map(({ a, ...s }) => s), target: { n: 'Tam', lat: 52.23, lon: 21.01 } });
  assert.ok(older.store.rows.get('f:abc').targetAlong > 0);
}

// Nothing like a real sign-up.
{
  const { tracker } = await fresh();
  assert.equal((await call(tracker, { ...follow, id: 'big', path: '?'.repeat(50_000) })).status, 413);
  assert.equal((await call(tracker, { ...follow, id: 'long', path: '?'.repeat(20_000) })).status, 400);
}

process.stdout.write('tracker: ok\n');

import assert from 'node:assert/strict';
import { usable, problems } from './feed-check.mjs';

const winter = Date.parse('2026-12-21T10:00:00Z');
const summer = Date.parse('2026-06-21T09:00:00Z');
const row = { VehicleNumber: '1001', Lat: 52.22, Lon: 21.01, Time: '2026-12-21 10:57:00' };
assert(usable([row], 1, winter));
assert(!usable([row], 1, winter + 1000));
assert(usable([{ ...row, Time: '2026-06-21 11:00:00' }], 2, summer));
assert(!usable([{ ...row, Lat: null }], 1, winter));
assert(!usable([], 2, winter));
const night = Date.parse('2026-12-21T01:00:00Z');
assert(usable([], 2, night));
assert(!usable([], 1, night));
assert(!usable(undefined, 2, night));

globalThis.fetch = async () => Response.json({ result: [row] }, { headers: { 'X-Tabor-Cache': 'STALE' } });
assert.match(await problems(), /fallback cache/);
assert.match(await problems('new'), /unconfirmed version/);
globalThis.fetch = async () => new Response('bad json');
assert.match(await problems(), /invalid JSON/);
globalThis.fetch = async () => new Response(null, { status: 502 });
assert.equal(await problems(), 'bus: HTTP 502, tram: HTTP 502');
console.log('feed checks: ok');

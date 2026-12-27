// node src/trips.test.mjs
import assert from 'node:assert/strict';
import { TripCache, trips } from './trips.js';

const bus = {
  vehicle: { agency: 'default', type: '3', id: '2013' },
  routeName: '523', brigade: '2', timestamp: 100000, delay: -81000, bearing: 0,
  headsign: 'Metro', upcomingStops: [{ name: 'Most' }, { name: 'Metro' }],
};
const tram = { ...bus, vehicle: { ...bus.vehicle, type: '0' }, headsign: null, delay: 0, upcomingStops: [] };
const rows = JSON.parse(trips([
  bus, tram, { ...bus, timestamp: 90000 }, { ...bus, vehicle: { ...bus.vehicle, agency: 'other', id: '9' } },
  { ...bus, brigade: null, timestamp: 100001 },
]));
assert.deepEqual(Object.keys(rows), ['BUS#2013', 'TRAM#2013']);
assert.deepEqual(rows['BUS#2013'], {
  line: '523', brigade: '2', time: 100000, bearing: 0, delay: -81000, destination: 'Metro', stops: ['Most', 'Metro'],
});
assert.equal(rows['TRAM#2013'].delay, undefined);

let now = 100000, calls = 0;
Date.now = () => now;
const storage = { get(key) { return this[key]; }, put(key, value) { this[key] = value; } };
let cache = new TripCache();
globalThis.fetch = async () => {
  calls++;
  if (calls === 2) throw new Error('offline');
  return Response.json({ positions: [bus] });
};
const read = () => cache.get(storage);
const batch = await Promise.all(Array.from({ length: 10 }, read));
for (const res of batch) assert.deepEqual((await res.json())['BUS#2013'], rows['BUS#2013']);
assert.equal(calls, 1);
now += 19999;
assert.equal((await read()).status, 200);
assert.equal(calls, 1);
now++;
assert.equal((await read()).status, 503);
cache = new TripCache();
now += 19999;
assert.equal((await read()).status, 503);
assert.equal(calls, 2);
now++;
assert.equal((await read()).status, 200);
assert.equal(calls, 3);
console.log('trips: ok');

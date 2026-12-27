// One Warsaw request for both kinds, through a named Durable Object shared by every edge.
// Only the trip details go to HUNT. Positions still come straight from the city's feed.
const URL = 'https://api.zbiorkom.live/api6-open/warsaw/positions/20.4,51.8,21.6,52.6?agencies=default';
const INTERVAL = 20_000;

export function trips(positions) {
  const rows = {};
  for (const p of positions) {
    const v = p?.vehicle;
    const kind = v?.type === '3' ? 'BUS' : v?.type === '0' ? 'TRAM' : null;
    if (!kind || v.agency !== 'default' || !/^\d+$/.test(v.id) || !Number.isSafeInteger(p.timestamp)) continue;
    if (typeof p.routeName !== 'string' || !p.routeName || typeof p.brigade !== 'string') continue;
    const key = `${kind}#${Number(v.id)}`;
    if (rows[key]?.time >= p.timestamp) continue;
    // Unmatched vehicles can have a bearing and a placeholder delay of zero.
    const destination = typeof p.headsign === 'string' && p.headsign.trim() || undefined;
    rows[key] = {
      line: p.routeName, brigade: p.brigade, time: p.timestamp,
      bearing: Number.isInteger(p.bearing) && p.bearing >= 0 && p.bearing < 360 ? p.bearing : undefined,
      destination, delay: destination && Number.isSafeInteger(p.delay) ? p.delay : undefined,
      stops: Array.isArray(p.upcomingStops) ? p.upcomingStops.map(s => s?.name).filter(n => typeof n === 'string' && n) : [],
    };
  }
  return JSON.stringify(rows);
}

export class TripCache {
  async get(storage) {
    // All callers wait for the same refresh and get their own response stream.
    this.pending ??= this.refresh(storage).finally(() => { this.pending = null; });
    await this.pending;
    return new Response(this.body, {
      status: this.body ? 200 : 503,
      headers: { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' },
    });
  }

  async refresh(storage) {
    // Keep the cooldown through eviction or a deployment, including after a failed call.
    this.next ??= (await storage.get('next')) ?? 0;
    if (Date.now() < this.next) return;
    this.body = null;
    this.next = Date.now() + INTERVAL;
    await storage.put('next', this.next);
    try {
      const res = await fetch(URL, {
        headers: { 'User-Agent': 'TABOR/1' }, redirect: 'manual', signal: AbortSignal.timeout(5000),
      });
      if (res.ok) this.body = trips((await res.json()).positions);
    } catch {
      console.warn('Warsaw trip details unavailable');
    }
    this.next = Date.now() + INTERVAL;
    await storage.put('next', this.next);
  }
}

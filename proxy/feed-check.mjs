// Shared by the minute check, GitHub's outside check and the deploy script.
// The city timestamps each vehicle in Warsaw local time, without an offset.
const warsaw = new Intl.DateTimeFormat('sv-SE', {
  timeZone: 'Europe/Warsaw', dateStyle: 'short', timeStyle: 'medium',
});
const feed = 'https://taborapi.thefilip.com/v1/vehicles';

export function usable(rows, type, now = Date.now()) {
  if (!Array.isArray(rows)) return false;
  const local = warsaw.format(now);
  // There can be no trams running between the last and first services.
  const night = type === 2 && local.slice(11, 13) < '05';
  if (!rows.length) return night;
  const clock = Date.parse(local.replace(' ', 'T') + 'Z');
  return rows.some(row => {
    if (typeof row?.VehicleNumber !== 'string' || !/^\d+$/.test(row.VehicleNumber)
        || !(row.Lat > 0 && row.Lat <= 90 && row.Lon > 0 && row.Lon <= 180)
        || typeof row.Time !== 'string') return false;
    const age = clock - Date.parse(row.Time.replace(' ', 'T') + 'Z');
    return Number.isFinite(age) && (night || (age >= -60000 && age <= 180000));
  });
}

export async function check(type, version) {
  const headers = { 'User-Agent': 'tabor-monitor/1' };
  if (version) headers['Cloudflare-Workers-Version-Overrides'] = `tabor-live="${version}"`;
  try {
    const res = await fetch(`${feed}?type=${type}${version ? `&probe=${version}` : ''}`, { headers, signal: AbortSignal.timeout(15000) });
    if (!res.ok) return `HTTP ${res.status}`;
    if (version && res.headers.get('X-Tabor-Version') !== version) return 'unconfirmed version';
    if (res.headers.get('X-Tabor-Cache') === 'STALE') return 'fallback cache';
    return usable((await res.json()).result, type) ? null : 'no usable positions';
  } catch {
    return 'unreachable or invalid JSON';
  }
}

export async function problems(version) {
  const [bus, tram] = await Promise.all([check(1, version), check(2, version)]);
  return [bus && `bus: ${bus}`, tram && `tram: ${tram}`].filter(Boolean).join(', ');
}

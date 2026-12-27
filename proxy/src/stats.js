// How many phones use TABOR a day, and on which build, without keeping anything that points
// back at a person. Each counted request leaves one row in Workers Analytics Engine (kept
// about three months): the build, what was asked for, and a phone tag.
//
// The tag is an HMAC of the IP and user agent, keyed with a secret plus Warsaw's date, so it
// changes every midnight and can't be worked back to an IP, or matched across days, by anyone
// without STATS_SECRET (a Worker secret nobody keeps a copy of). It's approximate: phones
// behind one carrier NAT on the same iOS build count once, and a phone moving from Wi-Fi to
// mobile data counts twice.
//
// The app requests both feeds even when HUNT filters the pins to buses. Count the
// smaller tram request so the larger bus response has more CPU time to spare.

const warsaw = new Intl.DateTimeFormat('sv-SE', { timeZone: 'Europe/Warsaw' });
const enc = new TextEncoder();
let daily;

export function count(request, env, ctx, what) {
  if (!env.STATS || !env.STATS_SECRET) return;
  const agent = request.headers.get('User-Agent') ?? '';
  const build = agent.match(/^Tabor\/(\d+)/)?.[1];
  if (!build) return;
  const ip = request.headers.get('CF-Connecting-IP') ?? '';
  // Warsaw's date goes in the row too, so a day's phones are counted over exactly the day their
  // tags lasted (a UTC day would straddle two tags and count late-night phones twice).
  const date = warsaw.format(new Date());
  ctx.waitUntil(tag(env.STATS_SECRET, date, `${ip} ${agent}`).then((phone) => {
    env.STATS.writeDataPoint({ indexes: [phone], blobs: [build, what, date], doubles: [1] });
  }));
}

async function tag(secret, date, text) {
  if (daily?.date !== date || daily.secret !== secret) {
    const key = await crypto.subtle.importKey('raw', enc.encode(`${secret} ${date}`), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
    daily = { date, secret, key };
  }
  const mac = new Uint8Array(await crypto.subtle.sign('HMAC', daily.key, enc.encode(text)));
  return [...mac.slice(0, 12)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

// AI bot hits on zlaptabor.app and thefilip.com, forwarded from site's proxy.ts.
export async function logBot(request, env) {
  if (request.method !== 'POST') return json({ result: 'POST only' }, 405);
  if (!env.BOT_LOG_TOKEN || !(await sameText(request.headers.get('Authorization') ?? '', `Bearer ${env.BOT_LOG_TOKEN}`))) {
    return json({ result: 'Unauthorized' }, 401);
  }
  let body;
  try {
    body = await request.json();
  } catch {
    return json({ result: 'Invalid JSON' }, 400);
  }
  const bot = clean(body?.bot, 64);
  if (!bot) return json({ result: 'bot is required' }, 400);
  const day = warsaw.format(new Date());
  env.BOT_STATS?.writeDataPoint({
    indexes: [bot],
    blobs: [bot, clean(body.host, 64), clean(body.path, 200), day, clean(body.country, 8), clean(body.ua, 200)],
    doubles: [1],
  });
  return new Response(null, { status: 204 });
}

function clean(value, max) {
  return typeof value === 'string' ? value.slice(0, max) : '';
}

async function sameText(a, b) {
  const [x, y] = await Promise.all([a, b].map((s) => crypto.subtle.digest('SHA-256', enc.encode(s))));
  return crypto.subtle.timingSafeEqual(x, y);
}

function json(obj, status) {
  return new Response(JSON.stringify(obj), { status, headers: { 'Content-Type': 'application/json; charset=utf-8' } });
}

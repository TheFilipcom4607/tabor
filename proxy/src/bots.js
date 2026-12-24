// Starts the repo's bots on time. GitHub runs scheduled workflows late or not at all (in
// November 2026 the nightly fleet run started 7-9 hours late, routes 9-13 hours late, and the
// "hourly" trials check ran about three times a day), so one Cloudflare cron here starts them
// with workflow_dispatch instead. Their own GitHub schedules stay as a backup: a second run
// finds nothing new, and each workflow's concurrency group keeps them from overlapping.
//
// It also starts the website's publish.yml, which puts a finished blog post up on its day (on
// 24 December 2026 GitHub had started neither of its two morning runs by 11:47). A post that's
// already up has no open pull request left, so starting it twice does nothing.
//
// Needs the secret GH_DISPATCH_TOKEN: a fine-grained token for TheFilipcom4607/tabor and
// TheFilipcom4607/site with Actions read and write, nothing else. It expires: a 401 in the
// logs means it's time for a new one (npx wrangler secret put GH_DISPATCH_TOKEN).

import { authorized } from './czynaczas.js';

const REPO = 'TheFilipcom4607/tabor';
const SITE = 'TheFilipcom4607/site';
const KEY = 'bots';
// Through our own URL, like the Tracker: placement keeps the fetch handler in Warsaw, but a cron
// run can land abroad, where ZTM drops the connection (it timed out all but once a day).
const FEED = 'https://taborapi.thefilip.com/v1/vehicles';
// A call that hangs, throws or brings one broken row must not take the rest of the hour's
// results with it: the health check reads them, and without them it sees last hour's.
const TIMEOUT_MS = 20_000;
const warsaw = new Intl.DateTimeFormat('sv-SE', { timeZone: 'Europe/Warsaw', dateStyle: 'short', timeStyle: 'medium' });

// The cron fires at :23 every hour (wrangler.toml). Hours are UTC, as in the workflows' cron.
export function due(date) {
  const h = date.getUTCHours();
  const runs = [];
  if (h === 1) runs.push('fleet.yml'); // 02:23 in Warsaw in winter
  if (h === 6) runs.push('routes.yml'); // after ZTM's morning GTFS
  if (h >= 4 && h <= 22) runs.push('trials.yml'); // trial buses run in service hours
  if (h === 7 || h === 10) runs.push('publish.yml'); // the site's blog, 08:23 in Warsaw in winter; 10 is a second try
  if (h === 9) runs.push('health.yml'); // after the night's and the morning's runs
  return runs;
}

export async function startBots(event, env) {
  const state = (await env.ROUTES.get(KEY, { type: 'json' })) ?? { dispatch: {}, seen: {}, since: null };
  await Promise.all([dispatchAll(event, env, state), noteSeen(state)]);
  await env.ROUTES.put(KEY, JSON.stringify(state));
}

// The day each vehicle last ran, for the "not seen for weeks" check (scripts/fleet_checks.py):
// the feed itself forgets a vehicle within hours. One KV write an hour, about 60 KB.
async function noteSeen(state) {
  // Warsaw's clock as text, a minute on: a row from later than that has a broken clock, and would
  // make every real one look old.
  const latest = warsaw.format(Date.now() + 60e3);
  let seenAt = '';
  for (const [kind, type] of [['BUS', 1], ['TRAM', 2]]) {
    let rows;
    try {
      const res = await fetch(`${FEED}?type=${type}`, { headers: { 'User-Agent': 'tabor-bots/1' }, signal: AbortSignal.timeout(TIMEOUT_MS) });
      rows = res.ok ? (await res.json())?.result : null;
    } catch { rows = null; }
    if (!Array.isArray(rows)) continue;
    rows = rows.filter((r) => /^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d$/.test(r?.Time) && !Number.isNaN(Date.parse(`${r.Time.replace(' ', 'T')}Z`)) && r.Time <= latest);
    if (!rows.length) continue;
    // Time is Warsaw wall-clock: fresh means within 10 minutes of the newest row.
    const newest = rows.reduce((a, r) => (r.Time > a ? r.Time : a), '');
    const cut = new Date(Date.parse(`${newest.replace(' ', 'T')}Z`) - 10 * 60e3).toISOString().slice(0, 19).replace('T', ' ');
    for (const r of rows) {
      if (!(r.Time >= cut)) continue;
      const k = `${kind}/${r.VehicleNumber}`, day = r.Time.slice(0, 10);
      if (!(state.seen[k] >= day)) state.seen[k] = day;
    }
    state.since ??= newest.slice(0, 10);
    // Whichever kind is newer: at night the trams' newest row is hours old.
    if (newest > seenAt) state.seenAt = seenAt = newest;
  }
}

// GET /v1/bots (token-gated): the dispatches' last results and the last-seen days.
export async function getBots(request, env) {
  if (!(await authorized(request, env))) return new Response('{"result":"Unauthorized"}', { status: 401 });
  const monitor = new URL(request.url).searchParams.has('monitor');
  const state = await env.ROUTES.get(monitor ? 'monitor' : KEY);
  return new Response(state ?? '{}', { headers: { 'Content-Type': 'application/json' } });
}

async function dispatchAll(event, env, state) {
  if (!env.GH_DISPATCH_TOKEN) {
    console.error('bots: no GH_DISPATCH_TOKEN');
    return;
  }
  const at = new Date(event.scheduledTime).toISOString();
  await Promise.all(due(new Date(event.scheduledTime)).map(async (workflow) => {
    const repo = workflow === 'publish.yml' ? SITE : REPO;
    let res;
    try {
      res = await fetch(`https://api.github.com/repos/${repo}/actions/workflows/${workflow}/dispatches`, {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${env.GH_DISPATCH_TOKEN}`,
          Accept: 'application/vnd.github+json',
          'User-Agent': 'tabor-live',
          'X-GitHub-Api-Version': '2022-11-28',
        },
        body: JSON.stringify({ ref: 'main' }),
        signal: AbortSignal.timeout(TIMEOUT_MS),
      });
    } catch (e) {
      // 0: GitHub didn't answer at all.
      state.dispatch[workflow] = { at, status: 0 };
      console.error(`bots: ${workflow} → ${e}`);
      return;
    }
    state.dispatch[workflow] = { at, status: res.status };
    if (res.ok) console.log(`bots: started ${workflow}`);
    else console.error(`bots: ${workflow} → ${res.status} ${(await res.text().catch(() => '')).slice(0, 200)}`);
  }));
}

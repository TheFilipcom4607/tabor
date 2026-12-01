// Starts the repo's bots on time. GitHub runs scheduled workflows late or not at all (in
// November 2026 the nightly fleet run started 7-9 hours late, routes 9-13 hours late, and the
// "hourly" trials check ran about three times a day), so one Cloudflare cron here starts them
// with workflow_dispatch instead. Their own GitHub schedules stay as a backup: a second run
// finds nothing new, and each workflow's concurrency group keeps them from overlapping.
//
// Needs the secret GH_DISPATCH_TOKEN: a fine-grained token for TheFilipcom4607/tabor with
// Actions read and write, nothing else. It expires: a 401 in the logs means it's time for a
// new one (npx wrangler secret put GH_DISPATCH_TOKEN).

const REPO = 'TheFilipcom4607/tabor';

// The cron fires at :23 every hour (wrangler.toml). Hours are UTC, as in the workflows' cron.
export function due(date) {
  const h = date.getUTCHours();
  const runs = [];
  if (h === 1) runs.push('fleet.yml'); // 02:23 in Warsaw in winter
  if (h === 6) runs.push('routes.yml'); // after ZTM's morning GTFS
  if (h >= 4 && h <= 22) runs.push('trials.yml'); // trial buses run in service hours
  return runs;
}

export async function startBots(event, env) {
  if (!env.GH_DISPATCH_TOKEN) {
    console.error('bots: no GH_DISPATCH_TOKEN');
    return;
  }
  await Promise.all(due(new Date(event.scheduledTime)).map(async (workflow) => {
    const res = await fetch(`https://api.github.com/repos/${REPO}/actions/workflows/${workflow}/dispatches`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${env.GH_DISPATCH_TOKEN}`,
        Accept: 'application/vnd.github+json',
        'User-Agent': 'tabor-live',
        'X-GitHub-Api-Version': '2022-11-28',
      },
      body: JSON.stringify({ ref: 'main' }),
    });
    if (res.ok) console.log(`bots: started ${workflow}`);
    else console.error(`bots: ${workflow} → ${res.status} ${(await res.text()).slice(0, 200)}`);
  }));
}

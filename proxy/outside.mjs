import { setTimeout as sleep } from 'node:timers/promises';
import { problems } from './feed-check.mjs';

async function heartbeat() {
  const res = await fetch('https://taborapi.thefilip.com/v1/bots?monitor', {
    headers: { Authorization: `Bearer ${process.env.ROUTES_UPLOAD_TOKEN}` },
    redirect: 'error', signal: AbortSignal.timeout(15000),
  });
  if (!res.ok) throw new Error(`Monitor HTTP ${res.status}`);
  const { at, error, since, incident } = await res.json();
  if (!at || Date.now() - at > 10 * 60000) throw new Error('No minute checks in the last ten minutes');
  if (error && Date.now() - since >= 120000) throw new Error(error);
  if (incident && Date.now() - incident.at < 5 * 60000) throw new Error(`Recovered after an outage: ${incident.error}`);
}

let error = await problems();
if (error) {
  // Give the proxy time to retry the city once its 15-second cooldown expires.
  await sleep(20000);
  error = await problems();
  if (error) throw new Error(error);
}
await heartbeat();
console.log('Both feeds and the minute monitor are responding.');

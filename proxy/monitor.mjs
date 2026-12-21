import { problems } from './feed-check.mjs';

// No public route. GitHub reads the heartbeat through the authenticated bots endpoint.
// Write on changes and every five minutes to stay below the free KV write allowance.
export default {
  async scheduled(event, env) {
    const at = event.scheduledTime;
    const [error, last] = await Promise.all([problems(), env.ROUTES.get('monitor', { type: 'json' })]);
    if (error) console.error(error);
    if (last && !!last.error === !!error && at - last.at < 300000) return;
    // Keep a sustained outage visible until the outside check has had time to run.
    const incident = last?.error && at - last.since >= 120000 ? { at, error: last.error } : last?.incident;
    const since = error ? last?.since ?? at : null;
    await env.ROUTES.put('monitor', JSON.stringify({ at, error, since, incident }));
  },
};

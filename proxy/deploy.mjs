// Run from proxy/ for a code update. Leave migrations and trigger changes to Wrangler.
import { execFileSync } from 'node:child_process';
import { setTimeout as sleep } from 'node:timers/promises';
import { problems } from './feed-check.mjs';

function wrangler(...args) {
  return execFileSync('wrangler', args, { encoding: 'utf8', stdio: ['inherit', 'pipe', 'inherit'] });
}

function active() {
  return JSON.parse(wrangler('deployments', 'status', '--json')).versions;
}

const start = active();
if (start.length !== 1) throw new Error('Already split. Check the active deployment first.');
const old = start[0].version_id;
const before = await problems();
if (before) throw new Error(`Existing feed unhealthy: ${before}`);

const upload = wrangler('versions', 'upload');
console.log(upload);
const next = upload.match(/Worker Version ID: ([a-f0-9-]{36})/)?.[1];
if (!next || next === old) throw new Error('Could not identify the uploaded version');

function deploy(...targets) {
  // Never replace a different release that started while these checks ran.
  const current = active();
  if (!current.some(v => v.version_id === old) || current.some(v => ![old, next].includes(v.version_id))) {
    throw new Error('Deployment changed during checks');
  }
  console.log(wrangler('versions', 'deploy', ...targets, '--yes'));
}

// Keep the control addressable until the new version also passes at full traffic.
for (const percent of [0, 5, 100]) {
  deploy(`${old}@${100 - percent}`, `${next}@${percent}`);
  // Probe both versions through the public host, across multiple cache windows.
  let failures = 0, passes = 0;
  for (let i = 0; i < 6 && passes < 3; i++) {
    await sleep(10000);
    const [error, control] = await Promise.all([problems(next), problems(old)]);
    console.log(`${percent}%: candidate ${error || 'OK'}, previous ${control || 'OK'}`);
    if (control || error.includes('unconfirmed version')) {
      passes = failures = 0;
    } else if (error) {
      passes = 0;
      if (++failures === 2) {
        deploy(`${old}@100`);
        throw new Error('Two failed checks with healthy control. Previous version restored to 100%.');
      }
    } else {
      failures = 0;
      passes++;
    }
  }
  if (passes < 3) throw new Error(`Checks inconclusive. Paused at ${percent}%.`);
}
deploy(`${next}@100`);

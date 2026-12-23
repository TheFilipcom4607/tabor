#!/usr/bin/env python3
"""Is every bot doing its job? For the issue "Boty: coś nie działa", which health.yml opens when
something's wrong and closes once it's fine. Its body is the list of problems, one per line.

- Each scheduled workflow has succeeded recently enough, and its last run didn't fail.
- No step failed quietly: steps that may fail without failing the run (continue-on-error) leave
  a "quiet failure" warning when they do, and the last run's warnings are read back.
- The tabor-live Worker can start the workflows (its token works) and notes the feed every hour.
- routes.json is fresh.

Usage:  bot_health.py <body.md>     (needs gh with GH_TOKEN and GH_REPO, and ROUTES_UPLOAD_TOKEN)
Writes body.md only when something's wrong.
"""
import json
import os
import subprocess
import sys
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

WORKER = "https://taborapi.thefilip.com"
# How long since a workflow last succeeded before it counts as stuck. Trials run hourly in the
# day (04-22 UTC) only.
MAX_AGE = {"fleet.yml": timedelta(hours=30), "routes.yml": timedelta(hours=30),
           "trials.yml": timedelta(hours=4)}
NAMES = {"fleet.yml": "nocna aktualizacja taboru", "routes.yml": "trasy",
         "trials.yml": "autobusy na testach i nowe numery"}
now = datetime.now(timezone.utc)


def gh(path):
    out = subprocess.run(["gh", "api", f"repos/{os.environ['GH_REPO']}/{path}"], check=True,
                         capture_output=True, text=True).stdout
    return json.loads(out)


def when(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00"))


def worker(path):
    req = urllib.request.Request(WORKER + path, headers={
        "Authorization": f"Bearer {os.environ.get('ROUTES_UPLOAD_TOKEN', '')}", "User-Agent": "tabor-health"})
    return json.loads(urllib.request.urlopen(req, timeout=30).read())


def workflows():
    problems = []
    for wf, age in MAX_AGE.items():
        if wf == "trials.yml" and not 6 <= now.hour <= 22:
            continue
        runs = [r for r in gh(f"actions/workflows/{wf}/runs?per_page=20")["workflow_runs"]
                if r["status"] == "completed" and r["conclusion"] != "cancelled"]
        name = NAMES[wf]
        ok = [r for r in runs if r["conclusion"] == "success"]
        if not ok or now - when(ok[0]["created_at"]) > age:
            last = f"ostatnio {when(ok[0]['created_at']):%d.%m %H:%M} UTC" if ok else "nigdy"
            problems.append(f"- **{name}** nie udała się od {age.total_seconds() / 3600:.0f} h ({last})")
        if runs and runs[0]["conclusion"] != "success":
            problems.append(f"- **{name}**: ostatni przebieg się nie udał ([log]({runs[0]['html_url']}))")
        if runs:
            for job in gh(f"actions/runs/{runs[0]['id']}/jobs")["jobs"]:
                for a in gh(f"check-runs/{job['id']}/annotations"):
                    if a.get("message", "").startswith("quiet failure: "):
                        step = a["message"].removeprefix("quiet failure: ")
                        problems.append(f"- **{name}**: krok „{step}” się nie udał ([log]({job['html_url']}))")
    return problems


def tabor_live():
    problems = []
    try:
        bots = worker("/v1/bots")
    except Exception as e:
        return [f"- **Worker**: nie odpowiada na /v1/bots ({e})"]
    for wf, d in (bots.get("dispatch") or {}).items():
        if d.get("status") != 204:
            hint = " — token GH_DISPATCH_TOKEN wygasł albo nie ma uprawnień" if d.get("status") in (401, 403, 404) else ""
            why = f"HTTP {d['status']}{hint}" if d.get("status") else "GitHub nie odpowiedział"
            problems.append(f"- **Worker** nie może uruchomić {wf}: {why}")
    if not bots.get("dispatch"):
        problems.append("- **Worker** jeszcze nic nie uruchomił (brak tokenu GH_DISPATCH_TOKEN?)")
    seen = bots.get("seenAt")
    # Wall-clock Warsaw time.
    if not seen or datetime.now(ZoneInfo("Europe/Warsaw")).replace(tzinfo=None) - datetime.fromisoformat(seen) > timedelta(hours=4):
        problems.append(f"- **Worker** nie zapisuje, kto jeździ (ostatnio: {seen or 'nigdy'})")
    try:
        built = worker("/v1/routes")["built"]
        if now.date() - datetime.fromisoformat(built[:10]).date() > timedelta(days=2):
            problems.append(f"- **trasy** na Workerze są z {built[:10]}")
    except Exception as e:
        problems.append(f"- **trasy**: nie da się odczytać routes.json ({e})")
    return problems


def main():
    problems = []
    for check in (workflows, tabor_live):
        try:
            problems += check()
        except Exception as e:
            problems.append(f"- sprawdzanie ({check.__name__}) samo się wysypało: {e}")
    if not problems:
        print("all bots fine")
        return
    text = "\n".join(problems) + "\n\n<sub>[Nie wiesz, co to?](https://zlaptabor.app/boty#boty)</sub>\n"
    print(text)
    Path(sys.argv[1]).write_text(text)


if __name__ == "__main__":
    main()

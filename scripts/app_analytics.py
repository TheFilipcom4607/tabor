#!/usr/bin/env -S uv run --script
# /// script
# dependencies = ["pyjwt", "cryptography"]
# ///
"""Where installs come from, out of App Store Connect's Analytics Reports (the API).

    scripts/app_analytics.py        the last 30 days
    scripts/app_analytics.py 90     the last 90

First-time downloads and product page views by source, then by campaign label (site, instagram,
qr…). Apple runs two to three days behind. The label table comes from the "detailed" reports,
where Apple drops any row under 5 people and adds noise, so small labels are missing or rough;
it is read weekly, which loses less than daily. Needs what app_downloads.py needs. The reports
were switched on on 2026-12-12 (an ONGOING request and a one-off snapshot for the history);
Apple stops an ongoing one that nobody reads for a long time. Downloads are kept in
build/analytics/, since an instance never changes."""
import collections, csv, datetime, gzip, io, json, subprocess, sys

from app_downloads import ROOT, secrets, token

API = "https://api.appstoreconnect.apple.com"
APP = "6816408610"
CACHE = ROOT / "build" / "analytics"
DOWNLOADS = "App Downloads"
ENGAGEMENT = "App Store Discovery and Engagement"


def curl(*args):
    return subprocess.run(["curl", "-sgf", *args], capture_output=True, check=True).stdout


def pages(path, tok):
    url = API + path
    while url:
        body = json.loads(curl("-H", f"Authorization: Bearer {tok}", url))
        yield from body["data"]
        url = body.get("links", {}).get("next")


def segment(seg):
    """One file of an instance, as a list of dicts."""
    cached = CACHE / f"{seg['attributes']['checksum']}.gz"
    if not cached.exists():
        CACHE.mkdir(parents=True, exist_ok=True)
        cached.write_bytes(curl(seg["attributes"]["url"]))
    text = gzip.decompress(cached.read_bytes()).decode()
    delimiter = "\t" if "\t" in text.split("\n", 1)[0] else ","
    return list(csv.DictReader(io.StringIO(text), delimiter=delimiter))


def rows(name, granularity, since, requests, tok):
    """Every row from `since` on. A date can be in several instances (late data, and the
    snapshot overlaps the daily feed): the newest processing date replaces the others."""
    best = {}  # date -> (processing date, its rows)
    for request in requests:
        for report in pages(f"/v1/analyticsReportRequests/{request}/reports?filter[name]={name.replace(' ', '%20')}", tok):
            for instance in pages(f"/v1/analyticsReports/{report['id']}/instances?filter[granularity]={granularity}&limit=200", tok):
                processed = instance["attributes"]["processingDate"]
                if processed < since:
                    continue
                days = collections.defaultdict(list)
                for seg in pages(f"/v1/analyticsReportInstances/{instance['id']}/segments", tok):
                    for row in segment(seg):
                        days[row["Date"]].append(row)
                for day, found in days.items():
                    if day >= since and (day not in best or processed > best[day][0]):
                        best[day] = (processed, found)
    return [row for day in sorted(best) for row in best[day][1]]


def first_downloads(found):
    return [r for r in found if r["Download Type"].lower() == "first-time download"]


def page_views(found):
    return [r for r in found if r["Event"].lower() == "page view" and r["Page Type"].lower() == "product page"]


def totals(found, column):
    sums = collections.Counter()
    for r in found:
        sums[r.get(column) or "(none)"] += int(r["Counts"])
    return sums


def table(title, column, downloads, views):
    d, v = totals(downloads, column), totals(views, column)
    print(f"\n{title}")
    if not d and not v:
        print("  nothing yet")
        return
    print(f"  {'':<20} {'page views':>10} {'downloads':>10}")
    for key in sorted(set(d) | set(v), key=lambda k: (-d[k], -v[k])):
        print(f"  {key:<20} {v[key]:>10} {d[key]:>10}")


def main():
    days = int(sys.argv[1]) if len(sys.argv) > 1 else 30
    since = (datetime.date.today() - datetime.timedelta(days=days)).isoformat()
    tok = token(secrets())
    requests = []
    for request in pages(f"/v1/apps/{APP}/analyticsReportRequests", tok):
        if request["attributes"].get("stoppedDueToInactivity"):
            print("Apple stopped the ongoing report for lack of reading: make a new request.")
        requests.append(request["id"])
    if not requests:
        sys.exit("No report requests: the analytics reports aren't switched on.")

    print(f"Since {since}. Apple runs 2-3 days behind.")
    table("By source", "Source Type",
          first_downloads(rows(f"{DOWNLOADS} Standard", "DAILY", since, requests, tok)),
          page_views(rows(f"{ENGAGEMENT} Standard", "DAILY", since, requests, tok)))
    table("By campaign label, whole weeks (rows under 5 people are left out, the rest rough)", "Campaign",
          first_downloads(rows(f"{DOWNLOADS} Detailed", "WEEKLY", since, requests, tok)),
          page_views(rows(f"{ENGAGEMENT} Detailed", "WEEKLY", since, requests, tok)))


if __name__ == "__main__":
    main()

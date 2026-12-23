#!/usr/bin/env python3
"""Signs that a vehicle is out in an event wrap that WRAPS doesn't have yet.

Event wraps (Christmas, Valentine's, summer…) are announced with a fleet number, but nobody
publishes them as data, so the rows in fetch_fleet.py's WRAPS are added by hand once a source
confirms them. This looks for the hints and lists them for a human:

- Vehicles on an event line in the live feed: anything that isn't a plain number or a routine
  lettered line (suburban L, night N, replacement Z and ZS, express E, cemetery C). The Christmas gift
  bus ran as M, Valentine's as W26, the summer bus as WAKACJE.
- New posts in MZA's news search for the words its wrap posts use. "spec" also catches
  timetable posts; that's the price of not missing "specjalnie oklejony". So each post's text
  goes to a decision model (MODEL, through OpenRouter's Decisions API; about $0.0001 a post),
  which says how likely it is to be about a dressed-up vehicle, and posts below WRAP_ODDS are
  dropped. compare_decision_models.py picks the model. Without a key (OPENROUTER_API_KEY, or
  the same in Config/Secrets.xcconfig), or when the model can't be reached, every
  post is listed, as before.

- czynaczas.pl's special vehicles (--special, written by czynaczas.py sync), now or coming up,
  with his text and dates, credited. Trial buses (9xx) are left to the trials issue. His list
  is hand-kept, so the dates are hints both ways (his email, 2026-11-10).

The city's December "Świąteczne pojazdy" post has no search to poll, so that one stays a habit.

Writes a Markdown issue body to the given path when there's anything, nothing when there isn't.
Exits 1 if neither the feed nor MZA could be read, so the caller leaves the issue alone.

--skip leaves out hints a human has already dismissed: one per line, a post's URL, a vehicle
as `BUS #1976 | M`, a special vehicle as `BUS #5887 | Autobus Wakacyjny Radia Kolor`, or the
`kod ab12cd` such entries showed as until 2026-11-19. The Action builds it from the wraps issues a human closed, for any reason;
the bot's own close dismisses nothing.

--check asks the model about the given posts and prints its odds.

Usage:  python3 scripts/possible_wraps.py <body.md> [--skip <file>] [--special <file>]
        python3 scripts/possible_wraps.py --check <post URL>...
"""
import argparse
import functools
import html
import json
import os
import re
import sys
import urllib.parse
import urllib.request
from datetime import date, datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parent.parent
FEED = "https://taborapi.thefilip.com/v1/vehicles?type={}"
MZA = "https://www.mza.waw.pl/?s={}&post_type=post"
# The model weeds out the timetable posts, so the net can be wide.
TERMS = ["spec", "oklej", "naklej", "ozdob", "świąteczn", "wakacyjn", "walentyn", "halloween"]
DECISIONS = "https://openrouter.ai/api/alpha/decisions"
# Picked by compare_decision_models.py over wrap_posts.json (2026-10-30): it gives the hardest
# wrap the widest margin over WRAP_ODDS. Pinned, as WRAP_ODDS goes with it.
MODEL = "typesafe/jev-1.14"
# Low on purpose (the user, 2026-10-30): a bad issue or two beats a missed wrap, which costs a
# sticker nobody can get again. Only posts the model is fairly sure about are dropped.
WRAP_ODDS = 0.1
# Lines that run every day: suburban L-1/L11, night N01, replacement Z-4/Z12 and ZS2
# ("zastępcza", #133), express E-1, cemetery C01 (around 1 November). Only when the timetable
# can't be read: with it, a line is routine if ZTM's GTFS has it (routes.json, rebuilt daily),
# which also catches a numbered special line, or it's a replacement or cemetery line, which the
# GTFS never carries.
ROUTINE = re.compile(r"\d+|(?:[LNZEC]|ZS)-?\d+")
NOT_IN_TIMETABLE = re.compile(r"(?:[ZC]|ZS)-?\d+")
ROUTES = "https://taborapi.thefilip.com/v1/routes"
# The feed keeps each vehicle's last row after it stops; an event line runs a weekend or so.
FEED_WINDOW = timedelta(days=3)
POST_WINDOW = timedelta(days=21)
# A post that names no bus this close to a known bus wrap's first day is about it, but only the
# nearest one: a second one (the "Prezentobus" of 15 Dec 2025, two weeks into another bus's wrap)
# must still show. In December the wraps start days apart, so between them they hid every post.
COVERED = timedelta(days=7)
HEADERS = {"User-Agent": "Mozilla/5.0 (tabor-fleet-action)"}


def get(url):
    return urllib.request.urlopen(urllib.request.Request(url, headers=HEADERS), timeout=30).read()


def timetable():
    """The lines in ZTM's GTFS, or None when routes.json can't be read."""
    try:
        return set(json.loads(get(ROUTES))["lines"])
    except Exception as e:
        print(f"couldn't read the timetable, going by line names: {e}", file=sys.stderr)
        return None


def event_lines():
    """(kind, number, line, last seen) for vehicles on a non-routine line lately."""
    out = {}
    lines = timetable()
    routine = ((lambda l: l in lines or NOT_IN_TIMETABLE.fullmatch(l)) if lines
               else ROUTINE.fullmatch)
    for kind, t in (("BUS", 1), ("TRAM", 2)):
        rows = json.loads(get(FEED.format(t)))["result"]
        # Errors come back as HTTP 200 with a string in "result".
        assert isinstance(rows, list) and rows, rows
        # Time is Warsaw wall-clock with no zone, so measure against the newest row.
        when = lambda r: datetime.fromisoformat(r["Time"])
        newest = max(when(r) for r in rows)
        for r in rows:
            line = r["Lines"].strip()
            if not line or routine(line) or newest - when(r) > FEED_WINDOW:
                continue
            key = (kind, r["VehicleNumber"])
            if key not in out or when(r) > when(out[key]):
                out[key] = r
    return [(k, n, r["Lines"].strip(), r["Time"][:16]) for (k, n), r in sorted(out.items())]


def mza_posts(today):
    """(date, title, url) of MZA posts from the last few weeks that match a wrap word."""
    posts = {}
    for term in TERMS:
        body = get(MZA.format(urllib.parse.quote(term))).decode("utf-8", "replace")
        # One block per post, so a date can't pair with the next post's title. The first result's
        # title is an <h3>, the rest <h2>s.
        for block in re.split(r'class="grid-posts-item\b', body)[1:]:
            day = re.search(r'<time datetime="(\d{4}\.\d\d\.\d\d)">', block)
            link = re.search(r'<h[23] class="news-box__title"><a href="([^"]+)">(.*?)</a>', block, re.S)
            if not day or not link:
                continue
            url, title = link.groups()
            posted = datetime.strptime(day.group(1), "%Y.%m.%d").date()
            if today - posted <= POST_WINDOW:
                posts[url] = (posted, html.unescape(re.sub(r"<[^>]+>", "", title)).strip(), url)
    return sorted(posts.values(), reverse=True)


# Asked twice a post: once for the model, once for the numbers it names.
@functools.lru_cache
def post_text(url):
    """A post's title and text, without the page around it."""
    page = get(url).decode("utf-8", "replace")
    title = re.search(r"<h1>(.*?)</h1>", page, re.S)
    body = page.split('single-grid-container__content', 1)[-1].split('single-grid-container__navigation', 1)[0]
    body = re.sub(r"<(script|style)\b.*?</\1>", " ", body, flags=re.S)
    text = html.unescape(re.sub(r"<[^>]+>", " ", body))
    text = re.sub(r"\s+", " ", text.split(">", 1)[-1]).strip()
    return (html.unescape(title.group(1)).strip() if title else ""), text[:8000]


def mentions(text):
    """Fleet numbers a post names: "o numerze bocznym 5887", "nr 1976", "#5919"."""
    found = re.findall(r"(?:\bnr\.?|\bnumer\w*(?:\s+(?:boczny|taborowy)\w*)?|#)\s*(\d{3,4})\b", text, re.I)
    return sorted(set(found), key=found.index)


def openrouter_key():
    key = os.environ.get("OPENROUTER_API_KEY")
    secrets = ROOT / "Config" / "Secrets.xcconfig"
    if not key and secrets.exists():
        m = re.search(r"^(?:TABOR_OPENROUTER_KEY|OPENROUTER_API_KEY)\s*=\s*(\S+)", secrets.read_text(), re.M)
        key = m and m.group(1)
    return key


def ask(title, text, key, model=MODEL):
    """(probability that the post is about a vehicle in a special wrap, cost in USD)."""
    request = {
        "model": model,
        "state": {"publisher": "MZA, Warsaw's city bus operator", "title": title, "post": text},
        "questions": {"wrap": {
            "type": "noul",
            "instructions": "Does this post say that a particular bus or tram is, or will be, "
                            "dressed up for an occasion: a themed wrap, special stickers or "
                            "decorations that change how the vehicle looks?",
            "criteria": {
                "true": "A vehicle is wrapped, stickered or decorated for an event, a holiday "
                        "(Christmas, Valentine's, Halloween, summer) or a campaign, e.g. "
                        "'specjalnie oklejony autobus', 'świąteczny autobus', 'Świętobus'.",
                "false": "Timetables, special or extra lines, route changes, rear-window ads, "
                         "new deliveries, jobs, safety advice, or events where the vehicles "
                         "look as they always do.",
            },
        }},
    }
    reply = json.loads(urllib.request.urlopen(urllib.request.Request(
        DECISIONS, data=json.dumps(request).encode(), method="POST",
        headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json"}),
        timeout=60).read())
    return reply["answers"]["wrap"]["noul"], reply.get("usage", {}).get("cost") or 0


def wrap_odds(posts):
    """{url: probability that the post is about a vehicle in a special wrap}, or {} without a key."""
    key = openrouter_key()
    if not key:
        print("no OpenRouter key: listing every post", file=sys.stderr)
        return {}
    odds = {}
    for url in posts:
        try:
            title, text = post_text(url)
            odds[url], cost = ask(title, text, key)
            print(f"{odds[url]:.0%}  {title}  ({cost} USD)", file=sys.stderr)
        except Exception as e:
            # A post the model couldn't judge is listed: better a hint too many than a wrap missed.
            print(f"couldn't ask {MODEL} about {url} ({e})", file=sys.stderr)
    return odds


def special_vehicles(path, fleet, today, skip):
    """czynaczas's special vehicles that are out now or coming, and not in already, as
    (kind, number, text, dates)."""
    from czynaczas import code
    kinds = {"3": "BUS", "0": "TRAM"}
    on_test = {(m["kind"], n) for m in fleet["models"] if m.get("onTest") for b in m["batches"] for n in b["numbers"]}
    out = []
    for s in json.loads(Path(path).read_text()):
        kind, _, number = s["id"].partition("/")
        # A date can be missing: no start counts as out today, no end as still out.
        kind, start, end = kinds.get(kind), (s.get("start_date") or "")[:10], (s.get("expiration_date") or "")[:10]
        text = " ".join((s.get("detailsText") or s.get("text") or "").replace("|", "/").split())
        if (not kind or not number.isdigit() or (end and end < today.isoformat()) or f"kod {code(s)}" in skip
                or f"{kind} #{number} | {text}" in skip):
            continue
        # Trial buses have their own issue, "Autobusy na testach", with his entry in it.
        if kind == "BUS" and re.fullmatch(r"9\d\d", number):
            continue
        # A wrap row or a trial bus already in fleet.json: nothing left to do about it.
        if (kind, int(number)) in on_test or any(
                (w["kind"], str(w["number"])) == (kind, number) and (not end or w["from"] <= end) and (start or today.isoformat()) <= w["to"]
                for w in fleet.get("wraps", [])):
            continue
        dates = " → ".join(f"{d[8:10]}.{d[5:7]}.{d[:4]}" if d else "?" for d in (start, end))
        out.append((kind, number, text, dates))
    return out


def uncovered(posts, fleet):
    """The posts that aren't about a wrap already in WRAPS. One is when it names fleet numbers and
    all are buses wrapped around its date, or (MZA's wrap posts show the number only in the
    photo) when it names none and is the nearest such post to a bus wrap starting within
    COVERED: "Najpiękniejszy autobus Warszawy" on the day #5913's Christmas wrap came out
    (2026-12-01) was all about it."""
    wraps = [w for w in fleet.get("wraps", []) if w["kind"] == "BUS"]
    done, unnamed, used = set(), [], set()
    for posted, _, url in posts:
        try:
            numbers = mentions(post_text(url)[1])
        except Exception:
            continue
        if not numbers:
            unnamed.append((posted, url))
            continue
        named = {n: [i for i, w in enumerate(wraps) if str(w["number"]) == n
                     and date.fromisoformat(w["from"]) - COVERED <= posted <= date.fromisoformat(w["to"])] for n in numbers}
        if all(named.values()):
            done.add(url)
            used.update(i for found in named.values() for i in found)
    # Nearest pairs first; a wrap explains one post, and a post needs one wrap.
    for days, i, url in sorted((abs(posted - date.fromisoformat(w["from"])), i, url)
                               for i, w in enumerate(wraps) for posted, url in unnamed):
        if days <= COVERED and i not in used and url not in done:
            used.add(i)
            done.add(url)
    return [p for p in posts if p[2] not in done]


def main():
    args = argparse.ArgumentParser()
    args.add_argument("body", nargs="?")
    args.add_argument("--skip", type=Path)
    args.add_argument("--special", type=Path)
    args.add_argument("--check", nargs="+", metavar="URL")
    args = args.parse_args()
    if args.check:
        wrap_odds(args.check)
        return
    if not args.body:
        sys.exit("give a body file, or --check <post URL>...")
    skip = set()
    if args.skip and args.skip.exists():
        skip = {l.strip() for l in args.skip.read_text().splitlines() if l.strip()}

    fleet = json.loads((ROOT / "Tabor/Resources/fleet.json").read_text())
    # Warsaw's day, not the runner's (UTC): a manual run between 23:00 and midnight Warsaw
    # would otherwise read yesterday's wrap windows.
    today = datetime.now(ZoneInfo("Europe/Warsaw")).date()
    # Wraps already in when the vehicle was seen: nothing to report about them. By that day, not
    # today, as the feed keeps a sighting for days after a wrap ends.
    known = lambda kind, number, seen: any(
        (w["kind"], str(w["number"])) == (kind, number) and w["from"] <= seen[:10] <= w["to"] for w in fleet.get("wraps", []))

    lines, posts, special, failed = [], [], [], []
    if args.special and args.special.exists():
        special = special_vehicles(args.special, fleet, today, skip)
    try:
        lines = [x for x in event_lines()
                 if not known(x[0], x[1], x[3]) and f"{x[0]} #{x[1]} | {x[2]}" not in skip]
    except Exception as e:
        failed.append(f"the live feed ({e})")
    try:
        posts = [p for p in mza_posts(today) if p[2] not in skip]
    except Exception as e:
        failed.append(f"MZA's news ({e})")
    # The model first: a post about something else mustn't be the one a wrap explains.
    odds = wrap_odds([u for _, _, u in posts])
    posts = uncovered([p for p in posts if odds.get(p[2], 1) >= WRAP_ODDS], fleet)
    for f in failed:
        print(f"couldn't read {f}", file=sys.stderr)
    if len(failed) == 2:
        sys.exit(1)
    if not lines and not posts and not special:
        print("no signs of an event wrap")
        return

    # Only the hints: zlaptabor.app/boty#oklejone explains them. A row goes in fetch_fleet.py's
    # WRAPS once a source (Radio Kolor, MZA, the city) names the fleet number and dates.
    out = []
    if posts:
        # "typesafe/jev-1.14" → "Jev 1.14"
        name = MODEL.split("/")[-1].replace("-", " ", 1).capitalize()
        out += ["**Posty MZA**", ""]
        for d, t, u in posts:
            notes = [f"{name}: {odds[u]:.0%}"] if u in odds else []
            try:
                numbers = mentions(post_text(u)[1]) if u in odds else []
            except Exception:
                numbers = []
            notes += [f"#{n}" for n in numbers[:5]]
            out.append(f"- {d:%d.%m.%Y} [{t}]({u})" + (" · " + ", ".join(notes) if notes else ""))
        out.append("")
    sys.path.insert(0, str(ROOT / "scripts"))
    from phototrans import Phototrans
    photo = Phototrans(fleet)
    if lines:
        out += ["**Na nietypowej linii**", "", "| Pojazd | Linia | Ostatnio | Sprawdź |", "|---|---|---|---|"]
        out += [f"| {k} #{n} | {l} | {t} | {photo.link(k, n)} |" for k, n, l, t in lines]
        out.append("")
    if special:
        # A table like the feed's, so the workflow dismisses and diffs it the same way: by the
        # first two cells, the vehicle and his text.
        out += ["**Pojazdy specjalne w [czynaczas.pl](https://czynaczas.pl)**", "",
                "| Pojazd | Opis | Kiedy | Sprawdź |", "|---|---|---|---|"]
        out += [f"| {k} #{n} | {t} | {d} | {photo.link(k, n)} |" for k, n, t, d in special]
        out.append("")
    if failed:
        out += ["Nie udało się odczytać: " + "; ".join(failed) + ".", ""]
    out.append("<sub>[Nie wiesz, co to?](https://zlaptabor.app/boty#oklejone)</sub>")
    text = "\n".join(out) + "\n"
    print(text)
    Path(args.body).write_text(text)


if __name__ == "__main__":
    main()

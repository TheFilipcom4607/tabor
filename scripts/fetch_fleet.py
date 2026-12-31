#!/usr/bin/env python3
"""Build Tabor/Resources/fleet.json: Warsaw's buses and trams, by model and batch.

Two sources, plus the hand-kept lists below:
- The last scrape of ZTM's vehicle database (https://www.ztm.waw.pl/baza-danych-pojazdow/),
  data/ztm-vehicles.json. It's the base, and kept as it is: where the sources disagree, ours
  wins, so model ids never change.
- The city's open-data vehicle list (dane.um.warszawa.pl, get_ztm_pojazdy), refreshed daily,
  data/ztm-pojazdy.json. It adds the vehicles the scrape hasn't got, each joining the model
  most of its type (idMarki) belongs to, plus each model's specs. It also says which vehicles
  still run and where they're based.

A vehicle the city stops listing is retired, never removed (build/drafts/retired-vehicles.md):
data/retired.json remembers it, and its model carries it under "retiredBatches" (a model that
has all gone, under "retiredModels"), which only apps that know retired vehicles read.

Usage:  python3 scripts/fetch_fleet.py            # fetch the city's list + build
        python3 scripts/fetch_fleet.py --offline  # rebuild from the saved files
        python3 scripts/fetch_fleet.py --scrape   # re-scrape ZTM's database too (slow)
        python3 scripts/fetch_fleet.py --tramwar  # refresh the coupled sets from tramwar.pl too
        python3 scripts/fetch_fleet.py --allow-drop  # let model ids disappear (on purpose)
        python3 scripts/fetch_fleet.py --touch    # restamp `fetched` even if nothing changed

The city's list needs TABOR_DANE_TOKEN, from the environment or Config/Secrets.xcconfig.
"""
import html
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from collections import Counter, defaultdict
from datetime import date, datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "data" / "ztm-vehicles.json"
CITY = ROOT / "data" / "ztm-pojazdy.json"
SETS = ROOT / "data" / "tramwar-sets.json"
LEDGER = ROOT / "data" / "retired.json"
OUT = ROOT / "Tabor" / "Resources" / "fleet.json"
DANE = "https://dane.um.warszawa.pl/api/action/get_ztm_pojazdy"
BASE = "https://www.ztm.waw.pl/baza-danych-pojazdow/"
# CloudFront rejects non-browser user agents.
HEADERS = {
    "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
                  "(KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36",
    "Accept": "text/html",
    "Accept-Language": "pl,en;q=0.8",
}
TRACTIONS = {"1": "BUS", "4": "TRAM"}
DELAY = 0.5

ROW = re.compile(r'<a href="([^"]+)" class="grid-row-active" role="row">(.*?)</a>', re.S)
CELL = re.compile(r'<div role="cell"[^>]*>(.*?)</div>', re.S)


def get(url):
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=30) as r:
                return r.read().decode("utf-8")
        except Exception as e:  # noqa: BLE001 — retry anything transient
            wait = 2 ** attempt
            print(f"  ! {e} — retry in {wait}s", file=sys.stderr)
            time.sleep(wait)
    raise RuntimeError(f"giving up on {url}")


def page_url(page, params):
    path = BASE if page == 1 else f"{BASE}page/{page}/"
    return path + "?" + urllib.parse.urlencode(params)


def scrape_list(params):
    """All rows for one filter combination, following pagination."""
    rows, page = [], 1
    while True:
        body = get(page_url(page, params))
        time.sleep(DELAY)
        found = ROW.findall(body)
        for href, inner in found:
            cells = [html.unescape(re.sub(r"<[^>]+>", "", c)).strip() for c in CELL.findall(inner)]
            if len(cells) < 5:
                continue
            q = urllib.parse.parse_qs(urllib.parse.urlparse(html.unescape(href)).query)
            rows.append({
                "ztmId": q.get("ztm_vehicle", [None])[0],
                "number": cells[0], "make": cells[1], "model": cells[2],
                "carrier": cells[3], "depot": cells[4],
            })
        last = max([int(n) for n in re.findall(r"baza-danych-pojazdow/page/(\d+)", body)] + [1])
        if not found or page >= last:
            return rows
        page += 1


def year_options(body):
    m = re.search(r'name="ztm_year"(.*?)</select>', body, re.S)
    return [v for v in re.findall(r'<option value="(\d{4})"', m.group(1))] if m else []


def scrape():
    first = get(BASE)
    years = year_options(first)
    if not years:
        # CloudFront answers some networks (e.g. CI runners) with a 200 challenge page
        # instead of the database; say so rather than building an empty fleet.
        title = re.search(r"<title>(.*?)</title>", first, re.S)
        raise RuntimeError(f"no year filter on the page — not the vehicle database? "
                           f"title={title.group(1).strip() if title else None!r}, {len(first)} bytes: "
                           f"{re.sub(r'\\s+', ' ', first[:400])!r}")
    vehicles = {}
    for traction, kind in TRACTIONS.items():
        for y in years:
            rows = scrape_list({"ztm_traction": traction, "ztm_year": y})
            if rows:
                print(f"{kind} {y}: {len(rows)}")
            for r in rows:
                vehicles[(kind, r["ztmId"] or r["number"])] = {**r, "kind": kind, "year": int(y)}
        rest = scrape_list({"ztm_traction": traction})
        missing = 0
        for r in rest:
            key = (kind, r["ztmId"] or r["number"])
            if key not in vehicles:
                vehicles[key] = {**r, "kind": kind, "year": None}
                missing += 1
        print(f"{kind}: {len(rest)} total, {missing} without year")
    out = sorted(vehicles.values(), key=lambda v: (v["kind"], v["number"]))
    RAW.parent.mkdir(exist_ok=True)
    RAW.write_text(json.dumps({"fetched": date.today().isoformat(), "source": BASE, "vehicles": out},
                              ensure_ascii=False, indent=0))
    return out


# ---------------------------------------------------------------- the city's list

def dane_token():
    token = os.environ.get("TABOR_DANE_TOKEN")
    if not token:
        secrets = ROOT / "Config" / "Secrets.xcconfig"
        m = re.search(r"^TABOR_DANE_TOKEN\s*=\s*(\S+)", secrets.read_text(), re.M) if secrets.exists() else None
        token = m and m.group(1)
    if not token:
        raise RuntimeError("no TABOR_DANE_TOKEN (environment or Config/Secrets.xcconfig)")
    return token


def fetch_city():
    """The city's vehicle list, trimmed to what the build uses, saved to data/ztm-pojazdy.json."""
    # The city times out on GitHub's runners, so the Action goes through the tabor-live Worker
    # (DANE_URL, with the upload token), as build_routes.py does for the GTFS.
    if os.environ.get("DANE_URL"):
        req = urllib.request.Request(os.environ["DANE_URL"], headers={
            **HEADERS, "Accept": "application/json",
            "Authorization": f"Bearer {os.environ['ROUTES_UPLOAD_TOKEN']}"})
    else:
        req = urllib.request.Request(DANE, data=b"{}", method="POST", headers={
            **HEADERS, "Accept": "application/json", "Content-Type": "application/json",
            "Authorization": dane_token()})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                d = json.loads(r.read())
            break
        except Exception as e:  # noqa: BLE001 — the city drops calls under load
            if attempt == 3:
                raise
            print(f"  ! {e} — retry in {2 ** attempt}s", file=sys.stderr)
            time.sleep(2 ** attempt)
    vehicles = [{
        "kind": kind, "number": v["numerTaborowy"], "idMarki": v["idMarki"], "year": v["rokProdukcji"],
        "carrier": v["nazwaOperatora"] or "", "depot": v["nazwaZajezdni"] or "",
        "colour": v["kolorPojazdu"],
    } for key, kind in (("busy", "BUS"), ("tramwaje", "TRAM")) for v in d[key]]
    keep = ("idMarki", "marka", "typ", "dlugosc", "rodzajZasilania", "zasilanie",
            "liczMiejscSiedzacychTab", "liczMiejscTab", "klimatyzacja", "podloga")
    types = {kind: [{k: t.get(k) for k in keep} for t in d[key]]
             for key, kind in (("markiBus", "BUS"), ("markiTramwaje", "TRAM"))}
    # Each kind on its own: with no trams at all there would still be 1,900 buses.
    count = Counter(v["kind"] for v in vehicles)
    if count["BUS"] < 1400 or count["TRAM"] < 600:
        raise RuntimeError(f"only {count['BUS']} buses and {count['TRAM']} trams in the city's list: not a usable answer")
    # Without its types (or with a field renamed) the list would still build, and take the specs
    # off every model: the Action's checks only look at the vehicles. Trams never had a drive.
    for kind, listed in types.items():
        gone = [k for k in keep if all(t[k] is None for t in listed)
                and not (listed and kind == "TRAM" and k in ("rodzajZasilania", "zasilanie"))]
        if gone:
            raise RuntimeError(f"no {', '.join(gone)} on any {kind} type in the city's list: not a usable answer")
    city = {"fetched": date.today().isoformat(), "source": DANE,
            "vehicles": sorted(vehicles, key=lambda v: (v["kind"], v["number"])), "types": types}
    CITY.write_text(json.dumps(city, ensure_ascii=False, indent=0))
    print(f"city: {len(vehicles)} vehicles, {sum(len(t) for t in types.values())} types")
    return city


# ---------------------------------------------------------------- tramwar.pl's sets

# Which car each coupled tram runs with, per tramwar.pl (a private site, so fetched by hand with
# --tramwar, never nightly). Sets change rarely, after a crash or a works visit, so the app only
# suggests them (issue #84).
TRAMWAR_SETS = ["https://tramwar.pl/tram105n.html", "https://tramwar.pl/tram105n2k.html"]


def fetch_sets():
    sets = []
    for url in TRAMWAR_SETS:
        req = urllib.request.Request(url, headers=HEADERS)
        with urllib.request.urlopen(req, timeout=30) as r:
            # ISO 8859-2; only the digits matter here.
            text = re.sub(r"<[^>]+>", " ", r.read().decode("latin-1"))
        # "1252+1251", or "1392"+1391" with quotes marking the second car to carry a number.
        found = [[int(n) for n in re.findall(r"\d{3,4}", m)]
                 for m in re.findall(r"\b\d{3,4}[\"']*(?:\+\d{3,4}[\"']*)+", text)]
        if len(found) < 15:
            raise RuntimeError(f"only {len(found)} sets on {url}: has the page changed?")
        sets += found
    SETS.write_text(json.dumps({"fetched": date.today().isoformat(), "source": TRAMWAR_SETS,
                                "sets": sorted(sets)}))
    print(f"tramwar: {len(sets)} sets")


def with_city(vehicles, city, report=True):
    """The scrape plus the vehicles only the city lists. A new number joins the model most
    numbers of its type (idMarki) already belong to; a type nothing known belongs to is
    printed for a human to place, and left out. A scrape row the city no longer lists is
    left out here (printed), unless STILL_RUNNING keeps it: the ledger brings it back as
    retired (`retired_rows`). The city's depot wins: it's refreshed daily, the scrape isn't."""
    listed = {(c["kind"], c["number"]): c for c in city["vehicles"]}
    votes = defaultdict(Counter)
    # Hand-added deliveries count as known too: they're how a brand-new type gets placed.
    known = [(v["kind"], v["number"], v["make"], v["model"]) for v in vehicles]
    known += [("BUS", str(n), make, model) for make, model, n, *_ in EXTRA_BUSES]
    for kind, number, make, model in known:
        if c := listed.get((kind, number)):
            votes[(kind, c["idMarki"])][(make, model)] += 1
    ours = {(v["kind"], v["number"]) for v in vehicles}
    out, added, unplaced, gone = [], Counter(), defaultdict(list), defaultdict(list)
    for v in vehicles:
        c = listed.get((v["kind"], v["number"]))
        if c:
            out.append({**v, "depot": c["depot"] or v["depot"]})
        elif (v["kind"], v["number"]) in STILL_RUNNING or not v["number"].isdigit():
            out.append(v)
        else:
            retired = RETIRED.get((v["kind"], v["make"], v["model"], short_carrier(v["carrier"])), set())
            if int(v["number"]) not in retired:
                gone[(v["kind"], v["make"], v["model"])].append(int(v["number"]))
    for (kind, number), c in sorted(listed.items()):
        if (kind, number) in ours or not number.isdigit():
            continue
        if not votes[(kind, c["idMarki"])]:
            unplaced[(kind, c["idMarki"])].append(number)
            continue
        make, model = votes[(kind, c["idMarki"])].most_common(1)[0][0]
        out.append({"ztmId": "", "number": number, "make": make, "model": model, "carrier": c["carrier"],
                    "depot": c["depot"], "kind": kind, "year": c["year"]})
        added[f"{make} {model}"] += 1
    if not report:
        return out
    for model, n in added.most_common():
        print(f"  + {n} from the city's list: {model}")
    types = {(kind, t["idMarki"]): t for kind, ts in city.get("types", {}).items() for t in ts}
    for (kind, id_marki), numbers in sorted(unplaced.items()):
        about = unplaced_about(types.get((kind, id_marki)), [listed[(kind, n)] for n in numbers])
        print(f"  ? {kind} type {id_marki} fits no model yet, left out: {', '.join(numbers)}{about}")
    for (kind, make, model), numbers in sorted(gone.items()):
        print(f"  - gone from the city's list, retired: {kind} {make} {model} {span(numbers)}")
    return out


def unplaced_about(t, rows):
    """What the city's list says about a type no model has yet, for the waiting issue, so placing
    it doesn't start with a dig through the JSON: " · city list: Solaris Urbino 18, Spalinowy,
    2026, R-4 "Stalowa" (R-13)". Mixed years or depots are counted ("R-2 … ×12, R-4 … ×8").
    The numbers come before it, and the issue's readers stop at the first " · "."""
    def counted(values):
        c = Counter(values)
        return ", ".join(v if len(c) == 1 else f"{v} ×{n}" for v, n in c.most_common())
    parts = []
    if t:
        parts.append(" ".join(filter(None, (t.get("marka"), t.get("typ")))))
        parts.append(t.get("rodzajZasilania") or "")
    parts.append(counted(str(r["year"]) for r in rows if r.get("year")))
    parts.append(counted(r["depot"] or "no depot" for r in rows))
    parts = [p for p in parts if p]
    return f" · city list: {', '.join(parts)}" if parts else ""


def span(numbers):
    """[1, 2, 3, 7] -> '1-3, 7'"""
    numbers, runs = sorted(numbers), []
    for n in numbers:
        if runs and n == runs[-1][1] + 1:
            runs[-1][1] = n
        else:
            runs.append([n, n])
    return ", ".join(f"{a}-{b}" if a != b else f"{a}" for a, b in runs)


# Both of ZTM's lists number a few heritage cars with a suffix. "403-1" is K #403 itself, the
# "Berlinek" (Warszawikia, kmkm.waw.pl; issue #33), not a trailer, and its fleet number is 403.
# MZA's Urbino 12 #1400 became heritage bus #6900 in October 2026 (phototrans.eu): the scrape
# still has the old number. Drop this once a scrape lists #6900 itself.
RENUMBER = {("TRAM", "403-1"): "403", ("BUS", "1400"): "6900"}


def renumbered(rows):
    return [{**r, "number": RENUMBER.get((r["kind"], r["number"]), r["number"])} for r in rows]


def load_raw():
    return renumbered(json.loads(RAW.read_text())["vehicles"])


# Gone for certain while the city still lists them: left out of its list here, so they read as
# retired, and their data/retired.json rows carry the last day they ran. Drop an entry once the
# city stops listing it. (kind, number).
SCRAPPED = {
    # An Urbino 18 hybrid, last run 28 Nov 2026, and its number closed in 2026 (phototrans.eu,
    # checked 2026-12-10). #8396 and #8399 were here too, until the city dropped them on 23 Dec.
    ("BUS", "8397"),
    # The rest of MZA's 2008 Urbino 18s in regular service left in December 2026 while
    # dane.um.warszawa.pl was down for maintenance: Woronicza's 12 (#8800, 8802, 8804, 8805, 8808,
    # 8823, 8843 on 12 Dec, #8826 on 28 Dec, #8807, 8817, 8824, 8825 by 29 Dec), Stalowa's 6
    # (#8820 on 17 Dec, #8813, 8814, 8821 on 28 Dec, #8822, 8879 on 29 Dec; MPP-only #8831 and
    # #8847 stay in service), and Ostrobramska's 4 (#8851 by 18 Dec, #8828, 8846, 8855 on 30 Dec,
    # with #8855 finishing at 22:32 on 188/4; Wawkom p=1183644..1184308, @aleksander_fotograf).
    *(("BUS", str(n)) for n in (
        8800, 8802, 8804, 8805, 8807, 8808, 8813, 8814, 8817, 8820, 8821,
        8822, 8823, 8824, 8825, 8826, 8828, 8843, 8846, 8851, 8855, 8879,
    )),
}


def load_city():
    city = json.loads(CITY.read_text())
    return {**city, "vehicles": [r for r in renumbered(city["vehicles"]) if (r["kind"], r["number"]) not in SCRAPPED]}


def source_rows():
    """Every vehicle row fleet.json is built from, before the hand-kept lists."""
    return with_city(load_raw(), load_city(), report=False) if CITY.exists() else load_raw()


# ---------------------------------------------------------------- retired vehicles

# A vehicle that leaves (a contract ends, it's scrapped or sold) stays in the book as retired:
# people who caught it keep it, and its model keeps its rarity. data/retired.json is the
# memory: each row as it was when the city's list last had it, plus the day it went missing.
# Only a fetch of the city's list writes it, so --offline rebuilds stay reproducible.
# Seeded on 2026-11-19 from the city list's git history (everything gone since 2026-09-28),
# less PKS Polonus's Iveco Crossway LEs (#35531, #39532, #39533): the whole model left before
# the App Store launch, and bringing it back would add an uncatchable LEGENDARY model to
# older apps' "All n legendary".

def load_ledger():
    return json.loads(LEDGER.read_text())["vehicles"] if LEDGER.exists() else []


def save_ledger(rows):
    rows = sorted(rows, key=lambda r: (r["kind"], int(r["number"]), r["make"], r["model"]))
    LEDGER.write_text("{\"vehicles\": [\n" + ",\n".join(json.dumps(r, ensure_ascii=False) for r in rows) + "\n]}\n")


def ledger_row(v, city_row, day):
    """A source row as the ledger keeps it: with the city's type and paint, for specs and liveries."""
    row = {k: v[k] for k in ("kind", "number", "make", "model", "carrier", "depot", "year")}
    if city_row:
        row |= {"idMarki": city_row.get("idMarki"), "colour": city_row.get("colour")}
    return {**row, "retired": day}


def update_ledger(before, after, old_city, day):
    """Rows the old city list gave and the new one doesn't are retired from `day`; ledger rows
    the city lists again are back in service. A number can go to another vehicle, which mustn't
    bring the old one back: the same one has the same type or, filed under a new type, the same
    build year."""
    now = defaultdict(list)
    for v in after:
        now[(v["kind"], v["number"])].append(v)
    running = lambda r: any((v["make"], v["model"]) == (r["make"], r["model"]) or v["year"] == r["year"]
                            for v in now[(r["kind"], r["number"])])
    city = {(c["kind"], c["number"]): c for c in old_city["vehicles"]}
    ledger = [r for r in load_ledger() if not running(r)]
    back = len(load_ledger()) - len(ledger)
    known = {(r["kind"], r["number"], r["make"], r["model"]) for r in ledger}
    fresh = [ledger_row(v, city.get((v["kind"], v["number"])), day) for v in before
             if not running(v) and v["number"].isdigit()
             and (v["kind"], v["number"], v["make"], v["model"]) not in known]
    save_ledger(ledger + fresh)
    if fresh or back:
        print(f"  ledger: {len(fresh)} newly retired, {back} back in service")


def retired_rows(rows):
    """The ledger's rows, marked retired, except where the same vehicle is in service again."""
    here = {(v["kind"], v["number"], v["make"], v["model"]) for v in rows}
    return [{"ztmId": "", **r} for r in load_ledger() if (r["kind"], r["number"], r["make"], r["model"]) not in here]


# Batches whose time in Warsaw ends on a known day: a contract ending, a sale. HUNT tags them
# LEAVING until then and LAST RUNS after, while they're still on the feed, and a tap on the tag
# says why. Only dates and reasons a source states. (model id, operator, last day, why in
# English, why in Polish, source.) Emitted as "leaving"; older apps ignore it.
LEAVING = [
    # ReloBus's articulated-bus contract (50 duties, since 31 Aug 2019) ends on 30 Nov 2026; MANs
    # #9701-9754 take over, and all 54 Urbinos are for sale (Warszawikia, phototrans, Autoline).
    ("bus-solaris-urbino-18cng", "ReloBus", "2026-11-30",
     "ReloBus's contract for its articulated buses ends on 30 November 2026. MAN Lion's City 18 "
     "hybrids #9701–9754 take over, and these Urbinos are up for sale.",
     "Umowa ReloBusu na autobusy przegubowe kończy się 30 listopada 2026. Zastąpią je hybrydowe "
     "MAN-y Lion's City 18 #9701–9754, a te Urbino idą na sprzedaż.",
     "Warszawikia, phototrans.eu"),
    # ReloBus's midibus contract ran from 22 Dec 2018 to 25 Oct 2026 (phototrans's ReloBus page);
    # the Vectio C hybrids #9001-9054 took over, and 34 old ones are for sale. 17 still ran on
    # 2026-11-19.
    ("bus-otokar-la16sr2bx", "ReloBus", "2026-10-25",
     "ReloBus's contract for these midibuses ended on 25 October 2026, after almost eight years. "
     "The new Otokar Vectio C hybrids #9001–9054 took over, and these are up for sale.",
     "Umowa ReloBusu na te midibusy skończyła się 25 października 2026, po prawie ośmiu latach. "
     "Zastąpiły je nowe hybrydowe Otokary Vectio C #9001–9054, a te idą na sprzedaż.",
     "phototrans.eu"),
    # Gdańsk's Bergmann #266 is lent until the end of 2026 (GUEST_TRAMS).
    ("tram-gdanska-fabryka-wagonow-bergmann", "GAiT", "2026-12-31",
     "Gdańsk's transport company GAiT lent it to Tramwaje Warszawskie for the 160th year of "
     "Warsaw's trams, until the end of 2026. Then it goes back to Gdańsk.",
     "Gdańskie Autobusy i Tramwaje wypożyczyły go Tramwajom Warszawskim na 160-lecie warszawskich "
     "tramwajów, do końca 2026 roku. Potem wraca do Gdańska.",
     "pulsgdanska.pl"),
]


# What the city calls each drive, for the model page.
DRIVES = {
    ("Spalinowy", "ON"): "diesel", ("Spalinowy", "CNG"): "cng", ("Spalinowy", "LNG"): "lng",
    ("EV", "EV"): "electric", ("EV", "H2"): "hydrogen",
}
# Vehicles in anything but ZTM's red and yellow, checked against photos: the city's list
# can't be trusted with this. Its scheme field says who specified the paint, not how it looks
# (#8802, "producencki", is plain red and yellow), and its colour field misses repaints (#5869
# is still "srebrny", silver, but has been red and yellow since at least May 2025).
# (kind, number) -> a `Livery` in the app, or None for plain red and yellow whatever the city
# says. Photos from phototrans.eu.
LIVERIES = {
    ("BUS", 8396): "greyRed",  # Urbino 18 hybrid: grey with a red skirt, Wawelska, March 2026
    ("BUS", 8397): "greyRed",  # the same, 2023 (no newer photo)
    ("BUS", 8399): "greyRed",  # the same, 16 July 2026
    # Autosan's own prototype Sancity 18LF LNG (owned by Autosan, plate R0 LNG), running for MZA
    # since 2022: Warsaw yellow and red with the maker's stickers (a stork on the front corner, a
    # bridge and skyline down the sides, "HALO WARSZAWO!"). phototrans, 7 Nov 2022, line E-1.
    ("BUS", 7890): "autosanPrototype",
    # The last set in regular service still in the old red and yellow, kept on purpose through
    # its NG III overhaul: phototrans, 12 Oct 2025 (al. Solidarności) and 19 Dec 2025 (Okopowa).
    ("TRAM", 1388): "lastRedYellow",
    ("TRAM", 1389): "lastRedYellow",
}
# TABOR's own notes on single vehicles: emitted per model as fleet.json's "notes"
# ({"5408": {"pl", "en", "source", "url"}}), which older builds ignore. Written in our own words
# from a source we can link, never from czynaczas.pl's remarks (those stay behind the Worker
# and carry his credit). (kind, number) -> (Polish, English, source name, link); a note about
# TABOR itself has no source. Candidates and what's still unchecked: build/drafts/vehicle-notes.md.
def _note(pl, en, source=None, url=None):
    return {"pl": pl, "en": en, **({"source": source, "url": url} if source else {})}


_HTP = "htp.org.pl"
# Wawkom is spotters' and drivers' word (the user OK'd it as a source, 2026-12-10): each note says when,
# and links the post itself.
_WAWKOM = "wawkom.waw.pl"
_WK = "https://wawkom.waw.pl/viewtopic.php?p="
_WIKIA = "Warszawikia"
_KMKM = "kmkm.waw.pl"
_MZA = "mza.waw.pl"
_FIRST_U10 = _note(
    "Jeden z trzech pierwszych Urbino 10 w MZA. Przyjechały 9 czerwca 2010, tydzień później pokazano je "
    "pod Pałacem Kultury, a 24 czerwca wyjechały na linię 153. Numery przejęły po Ikarusach 260 ze Stalowej.",
    "One of MZA's first three Urbino 10s. They arrived on 9 June 2010, were shown off outside the Palace of "
    "Culture a week later and entered service on line 153 on 24 June. Their numbers had belonged to "
    "Stalowa depot's Ikarus 260s.",
    _HTP, "https://www.htp.org.pl/solaris-urbino-10-dla-mza-warszawa/")
# Seats per type from the city's open-data list (its types table): the Tramicus's 63 against 42 for the next tram.
_TRAMICUS_SEATS = ("Ma 63 miejsca siedzące, zdecydowanie najwięcej ze wszystkich warszawskich tramwajów.",
                   "With 63 seats it has by far the most of any Warsaw tram.")
_LAST_SM18 = _note(
    "Jeden z dwóch ostatnich nowych Solbusów SM18, jakie wyjechały z fabryki w Solcu Kujawskim. "
    "Oba dotarły do Warszawy 11 kwietnia 2014.",
    "One of the last two new Solbus SM18s to leave the factory in Solec Kujawski. Both reached Warsaw on "
    "11 April 2014.",
    _HTP, "https://www.htp.org.pl/warszawa-10-lat-od-zakonczenia-dostaw-autobusow-solbus-sm18-do-mza/")
_POGOT = _note(
    "Pogotowie techniczne zbudowane z przedniego członu przegubowego Ikarusa 280: w miejscu przegubu ma "
    "szerokie drzwi i hak holowniczy, a w środku mały warsztat. Od 1986 powstało blisko sto takich „pogotów”.",
    "A breakdown vehicle built from the front half of an articulated Ikarus 280: wide doors and a tow hook "
    "where the joint was, and a small workshop inside. Nearly a hundred were converted from 1986 on.",
    _KMKM, "https://kmkm.waw.pl/ikarus-280a-pogotowie/")
_DROHOBYCH = (1811, 1812, 1819, 1843, 1848)

NOTES = {
    ("BUS", 5408): _note(
        "W lipcu 2016 przez dwa tygodnie woził pasażerów w Berlinie, na liniach X34 i M49, z napisem "
        "„Warschau grüsst Berlin”, na 25-lecie partnerstwa obu miast. W maju po Warszawie, na linii 180, "
        "jeździł w zamian piętrowy MAN z BVG.",
        "In July 2016 it spent two weeks carrying passengers in Berlin, on lines X34 and M49, with "
        "“Warschau grüsst Berlin” on its side, for 25 years of the two cities' partnership. In May a BVG "
        "double-decker MAN had run on Warsaw's line 180 in return.",
        "um.warszawa.pl", "https://um.warszawa.pl/-/warszawa-berlin-rewizyta"),
    ("BUS", 5869): _note(
        "Zbudowany w 2017 jako pokazowy autobus Solarisa. Przez pięć lat testowali go przewoźnicy m.in. w "
        "Berlinie, Bratysławie, Poznaniu, Łodzi i Olsztynie. W lipcu 2022 jeździł w Warszawie na linii 158 "
        "jako testowy #942, a rok później kupiło go MZA.",
        "Built in 2017 as Solaris's demonstrator. For five years operators tried it out in Berlin, "
        "Bratislava, Poznań, Łódź, Olsztyn and elsewhere. In July 2022 it ran in Warsaw on line 158 as "
        "trial bus #942, and MZA bought it a year later.",
        _HTP, "https://www.htp.org.pl/komunikacyjne-rodzynki-w-polsce-solaris-urbino-18-iv-5869-z-warszawskiego-mza/"),
    ("BUS", 1000): _FIRST_U10,
    ("BUS", 1001): _FIRST_U10,
    ("BUS", 1002): _FIRST_U10,
    ("BUS", 2045): _LAST_SM18,
    ("BUS", 2046): _note(
        "Jeden z dwóch ostatnich nowych Solbusów SM18, jakie wyjechały z fabryki w Solcu Kujawskim. "
        "Oba dotarły do Warszawy 11 kwietnia 2014. W kwietniu 2019 jako pierwszy klasyczny spalinowy Solbus "
        "SM18 dostał wyświetlacze i system R&G.",
        "One of the last two new Solbus SM18s to leave the factory in Solec Kujawski. Both reached Warsaw on "
        "11 April 2014. In April 2019 it became the first regular diesel Solbus SM18 to get R&G displays and "
        "onboard electronics.",
        "htp.org.pl, wawkom.waw.pl",
        "https://www.htp.org.pl/warszawa-10-lat-od-zakonczenia-dostaw-autobusow-solbus-sm18-do-mza/"),
    ("BUS", 7890): _note(
        "Pierwszy egzemplarz, testowy. Przyjechał w maju 2022 jako #7800, numer zmieniono później.",
        "The first one built, a test bus. It arrived in May 2022 as #7800 and was renumbered later.",
        _WIKIA, "https://warszawa.fandom.com/wiki/Autosan_Sancity_18LF_LNG"),
    # phototrans has one bus under both numbers, plate WL 7509X: the plate on #35142 in a photo of 2 Feb 2026 (#155).
    ("BUS", 36142): _note(
        "W lutym 2026 jeździł jeszcze jako #35142. Później zmieniono mu numer.",
        "In February 2026 it was still running as #35142. It was renumbered later.",
        "phototrans.eu", "https://phototrans.eu"),
    ("BUS", 8880): _note(
        "W 2020 dostał na próbę nowe białe wyświetlacze i ekrany LCD. W marcu 2025 wróciły stare.",
        "In 2020 it was fitted with new white displays and LCD screens as a trial. The old ones came back "
        "in March 2025.",
        _WIKIA, "https://warszawa.fandom.com/wiki/Solaris_Urbino_18"),
    ("BUS", 5870): _note(
        "1 marca 2020 jako pierwszy z nowych elektryków wyjechał na linię 503. Po pełnym kółku zostało mu "
        "60% baterii.",
        "On 1 March 2020 it was the first of the new electrics on line 503. After a full round trip it had "
        "60% of its battery left.",
        _WIKIA, "https://warszawa.fandom.com/wiki/Solaris_Urbino_18_electric"),
    ("TRAM", 3116): _note(
        "Pierwszy Swing w Warszawie: przyjechał w czerwcu 2010.",
        "Warsaw's first Swing: it arrived in June 2010.",
        _WIKIA, "https://warszawa.fandom.com/wiki/PESA_120Na"),
    ("TRAM", 4201): _note(
        "Pierwszy Hyundai w Warszawie. Dotarł 30 czerwca 2021 razem z #4202, a 16 lipca odbył pierwszą "
        "jazdę próbną. Oba przypłynęły z Korei statkiem AAL Bangkok (z Masan do Gdyni, 19 kwietnia – "
        "20 czerwca 2021) i oba mają w kabinie dodatkowe miejsce dla instruktora.",
        "Warsaw's first Hyundai. It arrived on 30 June 2021 together with #4202 and made its first test "
        "run on 16 July. Both came from Korea on the AAL Bangkok (Masan to Gdynia, 19 April – 20 June "
        "2021), and both have an extra instructor's seat in the cab.",
        # The ship and the seat are tramwar's, who asked for a link to the page each fact comes from.
        "Warszawikia, tramwar.pl", "https://www.tramwar.pl/tw140n.html"),
    ("TRAM", 4238): _note(
        "We wrześniu 2022 stał na targach InnoTrans w Berlinie.",
        "In September 2022 it was on show at the InnoTrans fair in Berlin.",
        _WIKIA, "https://warszawa.fandom.com/wiki/Hyundai_Rotem_140N"),
    ("TRAM", 4101): _note(
        # The 141N is one-way (tramwar tw141n), so not "dwukierunkowy" as this first said.
        "Pierwszy Hyundai 141N: dotarł 5 listopada 2021.",
        "The first Hyundai 141N: it arrived on 5 November 2021.",
        _WIKIA, "https://warszawa.fandom.com/wiki/Hyundai_Rotem_141N"),
    ("TRAM", 3014): _note(
        "Pierwszy 116Na w dzisiejszym malowaniu: dostał je w styczniu 2010.",
        "The first 116Na in today's livery: it got it in January 2010.",
        _WIKIA, "https://warszawa.fandom.com/wiki/Konstal_116N"),
    ("TRAM", 503): _note(
        "Pierwszy zbudowany wagon 13N (1959). Testowano go w Warszawie do kwietnia 1962. W 1984 miał iść "
        "na złom, ale zamieniono go nadwoziem z #753 i jeździł pod tym numerem do końca 13N w grudniu 2012. "
        "Od 2018 znów w fabrycznym wyglądzie.",
        "The first 13N ever built (1959). It was tested in Warsaw until April 1962. In 1984 it was due for "
        "scrap, but it swapped bodies with #753 and ran under that number until the 13Ns bowed out in "
        "December 2012. Back in its factory look since 2018.",
        _KMKM, "https://kmkm.waw.pl/13n-503/2/"),
    ("TRAM", 43): _note(
        "Najstarszy wagon w kolekcji: z pierwszej serii 130 tramwajów elektrycznych dla Warszawy, "
        "zamówionej w 1905 i zbudowanej latem 1906. Zagrał w „Pianiście” Polańskiego oraz w „Mieście 44”, "
        "gdzie wypatrzono, że miał współczesny pantograf zamiast przedwojennego pałąka.",
        "The oldest car in the collection: from Warsaw's first series of 130 electric trams, ordered in "
        "1905 and built in the summer of 1906. It appeared in Polański's “The Pianist” and in “Warsaw 44” "
        "(“Miasto 44”), where spotters noticed its modern pantograph in place of a pre-war trolley pole.",
        "kmkm.waw.pl, Interia, wawkom.waw.pl", "https://kmkm.waw.pl/a-43/"),
    ("TRAM", 838): _note(
        "Jedyny zbudowany 4Nj, fabrycznie jednokierunkowa wersja 4N z 1957. Zaczynał na Mokotowie, w 1966 "
        "pojechał do Szczecina jako #295 i przejechał tam ponad 2 mln km, a szczecińskie „eNki” przerabiano "
        "na jednokierunkowe na jego wzór. Po powrocie do Warszawy wyremontowany w 1997.",
        "The only 4Nj ever built: a 1957 factory one-way version of the 4N. It started out at Mokotów depot, "
        "went to Szczecin as #295 in 1966 and covered over 2 million km there, and Szczecin rebuilt its own "
        "N trams as one-way on its pattern. Back in Warsaw, it was restored in 1997.",
        _KMKM, "https://kmkm.waw.pl/4nj-838/3/"),
    ("TRAM", 1811): _note(
        "Doczepa, która nigdy nie woziła pasażerów w Warszawie: od 1961 jeździła w Szczecinie jako #370. "
        "Warszawscy miłośnicy tramwajów kupili ją za własne składki i wiosną 1997 sprowadzili do stolicy. "
        "Zwykle jeździ za wagonem #838.",
        "A trailer that never carried passengers in Warsaw service: from 1961 it ran in Szczecin as #370. "
        "Warsaw's tram fans bought it with money they raised themselves and brought it over in spring 1997. "
        "It usually runs behind #838.",
        _KMKM, "https://kmkm.waw.pl/4nd-1811/3/"),
    ("TRAM", 734): _note(
        "Nigdy nie był warszawskim tramwajem liniowym: zaczynał w 1952 w Katowicach jako #972, potem był "
        "tam wagonem nauki jazdy i gospodarczym. TW kupiły go w 1996, a w Warszawie pierwszych pasażerów "
        "przewiózł wiosną 1998. Do 2018 nosił numer 674.",
        "Never a Warsaw service tram: it started in Katowice in 1952 as #972, later serving there as a "
        "driving-school car and a works car. TW bought it in 1996 and it first carried passengers in Warsaw "
        "in spring 1998. Until 2018 it was numbered 674.",
        _KMKM, "https://kmkm.waw.pl/n-734/3/"),
    ("TRAM", 257): _note(
        "Z pierwszej serii tramwajów zbudowanej w niepodległej Polsce (1925) i pierwszy warszawski typ z "
        "pomostami przeszklonymi już w fabryce. We wrześniu 1939 stał w barykadzie na Wolskiej, a pod koniec "
        "wojny Niemcy wywieźli go do Poznania.",
        "From the first trams built in independent Poland (1925), and the first Warsaw type with end "
        "platforms glazed at the factory. In September 1939 it was part of a barricade on Wolska street, and "
        "late in the war the Germans took it to Poznań.",
        _KMKM, "https://kmkm.waw.pl/c-257/2/"),
    ("BUS", 6454): _note(
        "Jeden z pięciu Ikarusów 405 kupionych w 1994 na linię Airport-City z lotniska do centrum. W środku "
        "wciąż ma napisy dawno zamkniętej zajezdni Inflancka i naklejki ZTM o pierwszych kartach miejskich.",
        "One of five Ikarus 405 midibuses bought in 1994 for the Airport-City line from the airport to the "
        "centre. Inside it still has lettering from the long-closed Inflancka depot and ZTM stickers about "
        "the first city cards.",
        _KMKM, "https://kmkm.waw.pl/ikarus-405-6454/3/"),
    ("BUS", 395): _note(
        "Zbudowany w 1950 dla armii belgijskiej. Klub kupił wrak w Belgii i przywiózł go na lawecie 27 lipca "
        "2007, równo 60 lat i 5 dni po tym, jak pierwsze Chaussony wyjechały na ulice Warszawy. Zagrał m.in. "
        "w „Sztuce kochania” i „Człowieku z magicznym pudełkiem”.",
        "Built in 1950 for the Belgian army. The club bought the wreck in Belgium and it arrived on a "
        "flatbed on 27 July 2007, exactly 60 years and 5 days after the first Chaussons took to Warsaw's "
        "streets. It appeared in “The Art of Loving” (“Sztuka kochania”) and “The Man with the Magic Box” "
        "(“Człowiek z magicznym pudełkiem”).",
        "kmkm.waw.pl, wawkom.waw.pl", "https://kmkm.waw.pl/chausson-ah-48-395/3/"),
    ("TRAM", 607): _note(
        "Jeden z pierwszych warszawskich wagonów N (1949). W 1967 pojechał do Szczecina jako #117, potem był "
        "tam wagonem nauki jazdy, a krakowskie MPK odkupiło go i odnowiło w swoich kremowo-niebieskich "
        "barwach jako #107. W 2001 wrócił do Warszawy, gdzie przez pomyłkę dostał barwy liniowe z lat "
        "1993–2010; oryginalne kremowo-czerwone odzyskał w 2018.",
        "One of Warsaw's first N cars (1949). In 1967 it went to Szczecin as #117 and later became a "
        "driving-school car there; then Kraków's MPK bought it and restored it in Kraków's cream and blue as "
        "#107. Back in Warsaw from 2001, it was painted in the 1993–2010 service livery by mistake, and got "
        "its original cream and red back in 2018.",
        _KMKM, "https://kmkm.waw.pl/n-607/3/"),
    ("TRAM", 873): _note(
        "W Warszawie spędził tylko pierwsze cztery lata, a od 1965 jeździł w Szczecinie jako #291. W 1986 "
        "wrócił jako wagon spawalniczy S-15 i jeszcze raz, właśnie jako S-15, przewiózł pasażerów: 29 września "
        "1996 na linii T. Po remoncie, od 2016, znów jest dwukierunkowy i nosi numer 873.",
        "It spent only its first four years in Warsaw; from 1965 it ran in Szczecin as #291. In 1986 it came "
        "back as welding car S-15, and as S-15 it carried passengers once more, on line T on 29 September "
        "1996. Restored in 2016, it's two-way again and back to number 873.",
        _KMKM, "https://kmkm.waw.pl/4n-873/3/"),
    ("TRAM", 1620): _note(
        "Doczepa z Sanoka (1951). Po Warszawie, gdzie jeździła do 1968, przez 27 lat woziła pasażerów w "
        "Szczecinie jako #382, a w 1996 wróciła razem z wagonem #838. Dziś zwykle jeździ za „berlinką” #403.",
        "A trailer built in Sanok (1951). After Warsaw, where it ran until 1968, it spent 27 years carrying "
        "passengers in Szczecin as #382, and came back in 1996 together with #838. Today it usually runs "
        "behind the \"Berlinka\" #403.",
        _KMKM, "https://kmkm.waw.pl/nd-1620/3/"),
    ("BUS", 6954): _note(
        "Jedyny zachowany z kilkudziesięciu warszawskich Ikarusów 280 z mocnym, turbodoładowanym silnikiem "
        "MAN-a. Od ryku tego silnika wziął się przydomek „Bizon”, a przez jego rozmiar drugie drzwi "
        "przesunięto do przodu, więc łatwo go rozpoznać. W styczniu 2026 zajezdnia Stalowa skończyła jego "
        "odnowę.",
        "The only survivor of the few dozen Warsaw Ikarus 280s with a powerful turbocharged MAN engine. The "
        "engine's roar gave them the nickname \"Bizon\" (bison), and its size pushed the second door forward, "
        "so it's easy to tell apart. Stalowa depot finished restoring it in January 2026.",
        _MZA, "https://www.mza.waw.pl/bizon-odzyskal-moc/"),
    ("BUS", 6962): _note(
        "Jeden z trzech pierwszych Solarisów Urbino 15 w Warszawie: przyjechały na Redutową w grudniu 1999. "
        "Pierwsze miały żółtą obudowę silnika z tyłu, niedzieloną przednią szybę i inny układ siedzeń, a "
        "przyszły w miejsce Neoplanów, których fabryka pod Poznaniem przestała już budować.",
        "One of Warsaw's first three Solaris Urbino 15s, which reached Redutowa depot in December 1999. The "
        "first ones had a yellow engine cover at the back, a one-piece windscreen and a different seat "
        "layout, and they came in place of Neoplans, which the factory near Poznań had stopped building.",
        _WIKIA, "https://warszawa.fandom.com/wiki/Solaris_Urbino_15"),
    ("BUS", 160): _note(
        "Jeden z ostatnich miejskich Sanów H-100B (1973), jeździł w kaliskim MPK. W 2005 klubowicz, który na "
        "co dzień prowadzi karetkę, znalazł go we wsi pod Błaszkami, gdzie służył za komórkę. Klub kupił wrak "
        "i go odbudował.",
        "One of the last city San H-100Bs (1973); it ran for Kalisz's MPK. In 2005 a club member who drives "
        "an ambulance for a living found it in a village near Błaszki, serving as a shed. The club bought the "
        "wreck and rebuilt it.",
        _KMKM, "https://kmkm.waw.pl/san-h100b-160/3/"),
    ("BUS", 95): _note(
        "Nadwozie Jelcza na węgierskim podwoziu Csepel: na mocy umowy z 1983 Węgrzy dostarczali podwozia z "
        "napędem, a Polska płaciła m.in. Fiatami 126p i ciężarówkami Star.",
        "A Jelcz body on a Hungarian Csepel chassis: under a 1983 deal Hungary supplied the chassis and "
        "drivetrains, and Poland paid partly in Fiat 126ps and Star trucks.",
        _KMKM, "https://kmkm.waw.pl/jelcz-m11-95/2/"),
    ("BUS", 3434): _note(
        "Jedyny z MAN-ów #34xx, który od lat ma nowszy komputer R&G SRG-6000P i elektroniczną tablicę z numerem "
        "brygady; później dostał też komplet białych wyświetlaczy (Wawkom, lipiec 2026).",
        "The only one of the MAN #34xx to have had R&G's newer SRG-6000P computer for years, with an "
        "electronic duty-number sign; later it got a full set of white displays too (Wawkom, July 2026).",
        _WAWKOM, _WK + "1177495#p1177495"),
    **{("BUS", _n): _note(
        "Ich pantografy mają inne końcówki niż warszawskie ładowarki, zbudowane pod Solarisy, więc na "
        "solarisowym stanowisku na Konwiktorskiej Ursusy się nie naładują (Wawkom, 2017 i 2019).",
        "Their pantograph heads don't match Warsaw's chargers, which were built for Solarises, so the Ursuses "
        "can't charge at the Solaris stand at Konwiktorska (Wawkom, 2017 and 2019).",
        _WAWKOM, _WK + "1080980#p1080980") for _n in range(1990, 2000)},
    ("BUS", 1007): _note(
        "W październiku 2012 stał na Kleszczowej, żeby tamtejsi mechanicy mogli się na nim uczyć przed "
        "przyjazdem nowych Urbino 10, podobnych w obsłudze.",
        "In October 2012 it stood at Kleszczowa depot so the mechanics there could train on it before the "
        "new Urbino 10s, much the same to maintain, arrived.",
        _WAWKOM, _WK + "796124#p796124"),
    ("BUS", 8350): _note(
        "W kwietniu 2012 MZA testowało w nim Wi-Fi dla pasażerów: router wisiał nad przednią szybą. "
        "Był to tylko test; latem dziesięć innych Urbino 18 próbowało Wi-Fi od Orange, do listopada.",
        "In April 2012 MZA tried out passenger Wi-Fi in this bus, with a router above the windscreen. "
        "It was only a test; that summer ten other Urbino 18s tried Wi-Fi from Orange, until November.",
        _WAWKOM, _WK + "746803#p746803"),
    ("BUS", 8309): _note(
        "Jeden z dziesięciu Urbino 18 z 2010 roku, w których latem 2012 na próbę działało Wi-Fi od Orange "
        "(z naklejką przy drzwiach). Próba skończyła się 10 listopada 2012.",
        "One of ten 2010 Urbino 18s that tried out Wi-Fi from Orange in summer 2012, with a sticker by the "
        "door. The trial ended on 10 November 2012.",
        _WAWKOM, _WK + "762176#p762176"),
    # The other nine of #8309's ten; the sticker was only seen on #8309, so theirs leaves it out.
    **{("BUS", _n): _note(
        "Jeden z dziesięciu Urbino 18 z 2010 roku (#8300–8309), w których latem 2012 na próbę działało Wi-Fi "
        "od Orange. Próba skończyła się 10 listopada 2012.",
        "One of ten 2010 Urbino 18s (#8300–8309) that tried out Wi-Fi from Orange in summer 2012. The trial "
        "ended on 10 November 2012.",
        _WAWKOM, _WK + "769922#p769922") for _n in range(8300, 8309)},
    **{("TRAM", _n): _note(
        "W sierpniu 2011 wyjechał po modernizacji z klimatyzacją dla pasażerów, na roczną próbę. Duże okna "
        "przesuwne nie miały blokady, więc chłodziła słabo, i TW zrezygnowały z klimatyzowania stopiątek "
        "(Wawkom, 2011–15).",
        "In August 2011 this set came out of its overhaul with air-con for passengers, on a year's trial. Its "
        "big sliding windows couldn't be locked shut, so it cooled poorly, and TW dropped the idea of "
        "air-conditioned 105s (Wawkom, 2011–15).",
        _WAWKOM, _WK + "671842#p671842") for _n in (1427, 1428)},
    ("TRAM", 3131): _note(
        "W październiku 2019 wyjechał po remoncie NG z lusterkiem składanym elektrycznie, wtedy nowością w "
        "Swingach.",
        "In October 2019 it came out of its NG overhaul with a mirror that folds electrically, then new on "
        "Swings.",
        _WAWKOM, _WK + "1078934#p1078934"),
    ("TRAM", 3118): _note(
        "Jeden z czterech pierwszych Swingów, które przyszły z czarnym daszkiem nad kabiną (następne miały "
        "czerwony). Stracił go w remoncie NG w lipcu 2025, więc czarne zostały tylko #3117 i #3119.",
        "One of the first four Swings, which came with a black roof above the cab (later ones had red). It "
        "lost it in its NG overhaul in July 2025, leaving #3117 and #3119 as the black ones.",
        _WAWKOM, _WK + "1165428#p1165428"),
    **{("TRAM", _n): _note(
        "Razem ze składem #1388+#1389 to pierwsze tramwaje oficjalnie wpisane na stan nowej zajezdni R-5 "
        "Annopol, 17 marca 2025.",
        "Together with #1388+#1389, the first trams officially assigned to the new R-5 Annopol depot, on "
        "17 March 2025.",
        _WAWKOM, _WK + "1159707#p1159707") for _n in (1397, 1398)},
    **{("TRAM", _n): _note(
        "Zagrał na linii 18 w zwiastunie bollywoodzkiego hitu „Kick” z 2014 (ok. 1:27).",
        "Appeared on line 18 in the trailer for the 2014 Bollywood hit “Kick” (around 1:27).",
        "wawkom.waw.pl, YouTube", "https://www.youtube.com/watch?v=u-j1nx_HY5o") for _n in (1339, 1340)},
    ("TRAM", 2046): _note(
        "Tramwaje Warszawskie planowały przerobić go na następcę wagonu pomiarowego sieci #388, ale pudło "
        "okazało się zbyt skorodowane i w 2026 wrócił na stan zajezdni do ruchu liniowego.",
        "Tramwaje Warszawskie planned to rebuild it as the successor to overhead-wire measuring car #388, "
        "but its body turned out too corroded and in 2026 it went back onto the depot's books for passenger "
        "service.",
        _WAWKOM, _WK + "1175630#p1175630"),
    ("TRAM", 3129): _note(
        "W październiku 2025 wyjechał na linię 24 w okolicznościowym oklejeniu XIX Konkursu Chopinowskiego.",
        "In October 2025 it entered service on line 24 in a special wrap for the 19th Chopin Competition.",
        _WAWKOM, _WK + "1167900#p1167900"),
    ("TRAM", 3158): _note(
        "W 2026 jeździł w okolicznościowym oklejeniu Mistrzostw Świata w koszykówce 3×3.",
        "In 2026 it wore a special wrap for the 3×3 Basketball World Cup.",
        _WAWKOM, _WK + "1175716#p1175716"),
    ("BUS", 2201): _note(
        "Zagrał w filmie „Król Życia” (2015): na planie na Bukowińskiej udawał fikcyjną linię 144 z Wilanowa "
        "na Dworzec Centralny.",
        "Appeared in the 2015 film “Król Życia”: during filming on Bukowińska it played a fictional line 144 "
        "between Wilanów and Dworzec Centralny.",
        _WAWKOM, _WK + "934969#p934969"),
    ("BUS", 5955): _note(
        "Po naprawie w zewnętrznym serwisie jeździł w 2025 z inną czcionką numeru taborowego na przodzie.",
        "After a repair at an outside shop, in 2025 it was running with a different fleet-number font on "
        "the front.",
        _WAWKOM, _WK + "1161550#p1161550"),
    ("BUS", 8895): _note(
        "Drugi człon tego wozu mignął pod sądem przy al. Solidarności w 13. odcinku serialu „Misja Afganistan”.",
        "Its rear section appeared outside the courthouse on al. Solidarności in episode 13 of “Misja "
        "Afganistan”.",
        _WAWKOM, _WK + "1139118#p1139118"),
    ("BUS", 1078): _note(
        "We wrześniu 2014 grał linię 151 na planie zdjęciowym przy Bukowińskiej.",
        "Filmed on Bukowińska dressed as line 151 in September 2014.",
        _WAWKOM, _WK + "935032#p935032"),
    ("BUS", 289): _note(
        "W 2015 pojawił się jeszcze w trakcie remontu w serialu TVP „Prokurator”.",
        "Appeared mid-restoration in the 2015 TVP series “Prokurator”.",
        _WAWKOM, _WK + "982784#p982784"),
    ("TRAM", 3502): _note(
        "Jeden z sześciu dwukierunkowych Swingów, zamówionych na „kryzysową” trasę na Tarchomin przez most "
        "Północny. Pierwszy wyjechał 15 października 2012. Falowniki ustawiono tak, żeby ruszanie i "
        "hamowanie brzmiały przyjemniej niż w zwykłym Swingu. Kabinę przełącza się osobistą kartą "
        "motorniczego, a przełącznikiem na pulpicie wybiera się, które drzwi otworzyć: lewe, prawe czy z obu "
        "stron. Zimą 2024/2025 jeździł jako tramwaj świąteczny.",
        "One of six two-way Swings, ordered for the stopgap route to Tarchomin over the Północny bridge. "
        "The first entered service on 15 October 2012. Its inverters were tuned so starting and braking "
        "sound nicer than on a plain Swing. The driver switches cabs with a personal card, and a switch on "
        "the desk picks which doors open: left, right or both sides. In winter 2024/2025 it ran as Warsaw's "
        "Christmas tram.",
        "Warszawikia, tramwar.pl, wawkom.waw.pl", "https://www.tramwar.pl/tw120naduo.html"),
    ("TRAM", 3101): _note(
        "Jeden z piętnastu wagonów kupionych dla linii 9 po remoncie torów w Alejach Jerozolimskich. "
        "Pierwszy kurs z pasażerami: 20 sierpnia 2007. " + _TRAMICUS_SEATS[0] + " W dawnym malowaniu pojawił "
        "się w teledysku „E-samba” zespołu Wet Fingers.",
        "One of fifteen cars bought for line 9 after the tracks on Aleje Jerozolimskie were rebuilt. "
        "First run with passengers: 20 August 2007. " + _TRAMICUS_SEATS[1] + " In its old livery it appeared "
        "in Wet Fingers' “E-samba” music video.",
        "Warszawikia, dane.um.warszawa.pl, wawkom.waw.pl", "https://warszawa.fandom.com/wiki/PESA_120N"),
    ("TRAM", 1006): _note(
        "Tramwaj turystyczny z szafą w kształcie pianina, na którym można grać w czasie jazdy. Gdy wyjechał "
        "w maju 2012, miał też Wi-Fi dla pasażerów. W październiku 2025, w czasie XIX Konkursu "
        "Chopinowskiego, jeździł jako bezpłatny „tramwaj chopinowski”, w którym młodzi pianiści grali Chopina "
        "na żywo. To nie jest "
        "pierwotny #1006: tamten w 1990 trafił do Wrocławia, a Konstal przysłał nowy wagon, który przejął "
        "numer. Był też pierwszym tramwajem w Warszawie z wyłącznikiem szybkim na dachu: próbny "
        "zamontowano w 1995, po prawej stronie podstawy pantografu.",
        "A tourist tram with a piano-shaped cabinet that can be played during the ride. When it was launched "
        "in May 2012 it also had Wi-Fi for passengers. In October 2025, during the 19th Chopin Competition, it "
        "ran as the free “Chopin tram”, with young pianists playing Chopin live on board. It isn't the "
        "original #1006: that car went to Wrocław in 1990, and Konstal sent a new one that took over the "
        "number. It was also Warsaw's first tram with a high-speed circuit breaker on the roof: a trial one "
        "went on in 1995, just right of the pantograph's base.",
        # The breaker is tramwar's (his 1006", the second car of the number), linked as he asked. The Wi-Fi
        # is the city's launch notice, quoted on Wawkom (p752098). The Chopin tram is ZTM's release of
        # 13 Oct 2025 (ztm.waw.pl/informacje-prasowe/2025/10/13/chopinowski-tramwaj-zostaje-dluzej/),
        # whose photo shows #1006.
        "Warszawikia, tramwar.pl, wawkom.waw.pl, ZTM", "https://www.tramwar.pl/twws.html"),
    # Super Express, 2 Oct 2026. Its "28 października" can only be 28 September (a Monday, and the day the
    # city's list dropped them), so the note says autumn.
    **{("BUS", _n): _note(
        "Jesienią 2026, tydzień po ostatnich kursach w Warszawie, pojechał z czterema innymi Urbino 12 "
        f"({_others}) do Drohobycza na Ukrainie: to dar MZA i KMKM dla tamtejszego "
        "Caritasu. Członkowie klubu sami je tam zawieźli, z ponad 20 tonami darów w środku, m.in. na budowę "
        "hospicjum. Dostał dodatkowe ładowarki USB i wyświetlacz po ukraińsku, a gdy brakuje prądu, może "
        "służyć jako miejsce, gdzie można się ogrzać i zjeść ciepły posiłek.",
        "In autumn 2026, a week after its last runs in Warsaw, it went to Drohobych in Ukraine with four other "
        f"Urbino 12s ({_others}), a gift from MZA and the KMKM club to the local "
        "Caritas. Club members drove them there themselves, with over 20 tonnes of aid inside, including "
        "materials for a hospice. It got extra USB chargers and a display set up in Ukrainian, and during "
        "power cuts it can be a place to warm up and get a hot meal.",
        "Super Express",
        "https://www.se.pl/warszawa/trzaskowski-oddaje-je-ukrainie-autobusy-pojada-do-drohobycza-aa-NRgc-ktYy-iuRY.html")
       for _n in _DROHOBYCH for _others in [", ".join(f"#{x}" for x in _DROHOBYCH if x != _n)]},
    # Both phototrans vehicle pages say MPP-only since Jan 2022; #8847's newest photo (30 Dec 2025) shows MPP
    # on its sign. What the line does: the city's 19115 page. #8831's link is its MPP photo (Dec 2023).
    **{("BUS", _n): _note(
        f"Od stycznia 2022 jeździ tylko na specjalnej linii MPP (Mobilny Punkt Poradnictwa), razem z #{_o}. "
        "Codziennie od rana bezpłatnie wozi osoby w kryzysie bezdomności spod Dworca Wschodniego między "
        "noclegowniami, jadłodajniami, łaźnią i punktami pomocy, a w środku dyżurują streetworkerzy.",
        f"Since January 2022 it has run only on the special line MPP (Mobile Advice Point), together with "
        f"#{_o}. Every morning it carries homeless people free of charge from Dworzec Wschodni between "
        "shelters, soup kitchens, the bathhouse and help points, with street workers on board.",
        "phototrans.eu, warszawa19115.pl", _url)
       for _n, _o, _url in ((8831, 8847, "https://phototrans.eu/14,1238915,0,Solaris_Urbino_18_8831.html"),
                            (8847, 8831, "https://phototrans.eu/15,195353,0.html"))},
    ("BUS", 8855): _note(
        "Ostatni liniowy Solaris Urbino 18 z rocznika 2008 w MZA: 30 grudnia 2026 o 22:32 zjechał z ostatniego "
        "kursu na linii 188 (brygada 4). Z tej dostawy zostały jeszcze tylko #8831 i #8847 na specjalnej linii MPP.",
        "MZA's last 2008 Solaris Urbino 18 in regular service: on 30 December 2026 at 22:32 it came off its "
        "last run on line 188 (duty 4). From that year only #8831 and #8847 remain, on the special line MPP.",
        "wawkom.waw.pl, @aleksander_fotograf", _WK + "1184308#p1184308"),
    ("BUS", 8731): _note(
        "Przyjechał w 2001 jako #8102, numer 8731 dostał około 2005. Po wycofaniu w 2019 dwa lata stał "
        "rozebrany z wyposażenia i czekał na złom. W maju 2021 trafił do KMKM. W 2025 pojawił się w 2. odcinku "
        "2. sezonu serialu „Krucjata”.",
        "It arrived in 2001 as #8102 and became #8731 around 2005. After it was withdrawn in 2019 it stood "
        "for two years, stripped of its equipment and waiting for the scrapyard. KMKM got it in May 2021. "
        "In 2025 it appeared in season 2, episode 2 of the series “Krucjata”.",
        "htp.org.pl, wawkom.waw.pl",
        "https://www.htp.org.pl/solaris-urbino-15-8731-zabytkowa-deskorolka-w-warszawie/"),
    ("BUS", 646): _POGOT,
    ("BUS", 691): _POGOT,
    ("BUS", 3873): _note(
        "Zbudowany w 1980 we Francji, jeździł w Orleanie. W 1991 razem z trzydziestoma innymi podarowano go "
        "Krakowowi, a na koniec woził klientów na darmowej linii do Carrefoura. KMKM kupił go w 2005 jako "
        "prawdopodobnie ostatniego Berlieta PR100 w Polsce. Do Warszawy przyjechał o własnych siłach.",
        "Built in France in 1980, it ran in Orléans. In 1991 it was given to Kraków along with thirty "
        "others, and it ended its working life on a free shuttle to a Carrefour. KMKM bought it in 2005 as "
        "probably the last Berliet PR100 in Poland. It drove to Warsaw under its own power.",
        _KMKM, "https://kmkm.waw.pl/berliet-pr100-3873/"),
    ("BUS", 70504): _note(
        "Mimo nazwy nie jest węgierski: to owoc współpracy Jelcza z jugosłowiańskim Ikarusem z belgradzkiego "
        "Zemunu. Nadwozie jest jugosłowiańskie, a silnik i skrzynia biegów polskie.",
        "Despite the name it isn't Hungarian: it comes from Jelcz's partnership with Yugoslavia's Ikarus, "
        "of Zemun in Belgrade. The body is Yugoslav; the engine and gearbox are Polish.",
        _KMKM, "https://kmkm.waw.pl/ikarus-zemun-ik-160p-70504/"),
    ("BUS", 6900): _note(
        "Do października 2026 jeździł jako #1400. Numer 6900 dostał, gdy został autobusem zabytkowym.",
        "Until October 2026 it ran as #1400. It got number 6900 when it became a heritage bus.",
        "phototrans.eu", "https://phototrans.eu"),
    ("BUS", 1971): _note(
        "Ikona TABOR-u jest narysowana na podstawie tego autobusu.",
        "TABOR's app icon is drawn from this bus."),
    # Event wraps from before Christmas 2026: never collectable forms (see WRAPS), only told here.
    # Months, not days: an event's dates aren't the wrap's. Each has two sources or one and a photo.
    ("BUS", 4323): _note(
        "Świąteczny autobus zimy 2021/22: od grudnia jeździł oklejony jak zielono-czerwony prezent, "
        "z napisem „Jestem świąteczny”.",
        "The Christmas bus of winter 2021/22: from December it ran wrapped as a green-and-red present, "
        "with “Jestem świąteczny” (“I'm Christmassy”) on it.",
        _MZA, "https://www.mza.waw.pl"),
    ("BUS", 5899): _note(
        "Świąteczny autobus zimy 2023/24, w granatowo-różowym oklejeniu.",
        "The Christmas bus of winter 2023/24, in a navy and pink wrap.",
        _MZA, "https://www.mza.waw.pl"),
    ("BUS", 5919): _note(
        "Świąteczny autobus zimy 2024/25.",
        "The Christmas bus of winter 2024/25.",
        _MZA, "https://www.mza.waw.pl"),
    ("BUS", 5887): _note(
        "Autobus od okazji. W październiku 2025 jeździł w różowym oklejeniu z klawiaturą na Konkurs "
        "Chopinowski, w grudniu jako „Świętobus”, a latem 2026 jako wakacyjny „Magiczny autobus”.",
        "The bus for every occasion. In October 2025 it wore a pink wrap with piano keys for the Chopin "
        "Competition, in December it was the Christmas “Świętobus”, and in summer 2026 the holiday "
        "“Magiczny autobus”.",
        _MZA, "https://www.mza.waw.pl"),
    ("BUS", 1976): _note(
        "26 października 2025 na specjalnej linii H1 dowoził pasażerów "
        "ze stacji metra Imielin na Strasznie Fajny Piknik w Arenie Ursynów. "
        "Na bokach miał dynie i duchy, a dolny pas był fioletowy zamiast czerwonego.",
        "On 26 October 2025, decked out in pumpkins and ghosts, it ran on route H1 "
        "from Imielin metro station to the Halloween picnic at Arena Ursynów. "
        "The usual red stripe along the bottom was purple.",
        "passa.waw.pl", "https://www.passa.waw.pl/artykul/strasznie-fajny-piknik-ursynowskie-halloween,10230"),
    ("BUS", 1919): _note(
        "W grudniu 2025 jeździł jako „Prezentobus”, świąteczny autobus Radia Kolor i MZA.",
        "In December 2025 it ran as the “Prezentobus”, Radio Kolor and MZA's Christmas gift bus.",
        "radiokolor.pl", "https://radiokolor.pl"),
    ("BUS", 1915): _note(
        "W walentynki 2026 jeździł jako „Zakochany autobus” na specjalnej linii W26.",
        "For Valentine's Day 2026 it ran as the “Zakochany autobus” (“bus in love”) on special line W26.",
        "radiokolor.pl", "https://radiokolor.pl"),
    ("TRAM", 3148): _note(
        "Świąteczny tramwaj zimy 2025/26.",
        "The Christmas tram of winter 2025/26.",
        "um.warszawa.pl", "https://um.warszawa.pl"),
    ("TRAM", 2028): _note(
        "W listopadzie 2022 jeździł jako reklama LEGO, z Mikołajem na burcie.",
        "In November 2022 it ran as a LEGO advert, with Santa on its side.",
        "wgkm.waw.pl", "https://wgkm.waw.pl"),
}
# The same note on every vehicle of a batch, worded for one of them (the user, 2026-11-12).
# Never on a vintage vehicle or works car that shares a number with the batch: #1983 is a Yutong and
# KMKM's Jelcz 272 MEX, #2112 a 105N2k/2000 and a welding car.
BATCH_NOTED = set()
for _kind, _numbers, _batch_note in (
    ("BUS", range(4500, 4529), _note(
        "Do 2024 jeździł u Michalczewskiego, z numerem z zakresu 9671–9699. MZA odkupiło wszystkie 29 "
        "Scanii, gdy przewoźnik przedwcześnie zakończył kontrakt.",
        "Until 2024 it ran for Michalczewski, numbered somewhere in 9671–9699. MZA bought all 29 Scanias "
        "when the operator's contract ended early.",
        _WIKIA, "https://warszawa.fandom.com/wiki/Scania_CityWide_12_LF_CNG")),
    ("BUS", range(1901, 1911), _note(
        "Jeden z dziesięciu pierwszych elektrycznych autobusów MZA. Od czerwca 2015 woziły pasażerów "
        "linią 222 po Trakcie Królewskim. Baterie zajęły dwa miejsca przy środkowych drzwiach, a silnik "
        "trzyosobową „galerię” za trzecimi. Pantografy dostały dopiero na początku 2017, wcześniej ładowały "
        "się tylko z kabla.",
        "One of MZA's first ten electric buses. From June 2015 they carried passengers on line 222 along "
        "the Royal Route. The batteries took two seats by the middle door, and the motor the three-seat "
        "bench behind the third. Pantographs only came in early 2017; until then they charged by cable only.",
        _HTP, "https://www.htp.org.pl/10-lat-pierwszych-autobusow-elektrycznych-w-mza-warszawa/")),
    # The 2026 Yutongs have cameras for mirrors (MZA's 2023-25 tender specs require them; photos of
    # #1956 and #1967), the 2024 ones classic mirrors (#1972, #1974, #1986).
    ("BUS", range(1940, 1970), _note(
        "Yutongi to pierwsze elektryki MZA bez pantografu. Ładują się tylko z kabla w zajezdni, a kolor "
        "oświetlenia LED w środku wybiera kierowca. W porównaniu z pierwszą dostawą z 2024 roku w tych z 2026 "
        "zniknęły lusterka, które zastąpiły kamery, a na dachu pojawiły się panele fotowoltaiczne.",
        "The Yutongs are MZA's first electric buses without a pantograph. They charge only by cable at the "
        "depot, and the driver can choose the colour of the interior LED lighting. Two things changed between "
        "the 2024 and 2026 deliveries. Cameras replaced the mirrors, and solar panels appeared on the roof.",
        "Warszawikia, mza.waw.pl", "https://www.mza.waw.pl/wp-content/uploads/2025/07/Wybor-oferty-najkorzystniejszej-Zadanie-I.pdf#page=2")),
    ("BUS", range(1970, 1988), _note(
        "Yutongi to pierwsze elektryki MZA bez pantografu: ładują się tylko z kabla w zajezdni. W środku "
        "mają kolorowe oświetlenie LED, którego barwę ustawia kierowca.",
        "The Yutongs are MZA's first electrics without a pantograph: they charge only by cable at the depot. "
        "Inside, the LED lighting changes colour, set by the driver.",
        _WIKIA, "https://warszawa.fandom.com/wiki/Yutong_U12")),
    ("TRAM", range(3501, 3507), _note(
        "Jeden z sześciu dwukierunkowych Swingów, zamówionych na „kryzysową” trasę na Tarchomin przez most "
        "Północny. Pierwszy wyjechał 15 października 2012. Falowniki ustawiono tak, żeby ruszanie i "
        "hamowanie brzmiały przyjemniej niż w zwykłym Swingu. Kabinę przełącza się osobistą kartą "
        "motorniczego, a przełącznikiem na pulpicie wybiera się, które drzwi otworzyć: lewe, prawe czy z obu "
        "stron.",
        "One of six two-way Swings, ordered for the stopgap route to Tarchomin over the Północny bridge. "
        "The first entered service on 15 October 2012. Its inverters were tuned so starting and braking "
        "sound nicer than on a plain Swing. The driver switches cabs with a personal card, and a switch on "
        "the desk picks which doors open: left, right or both sides.",
        # The sound, card and switch are tramwar's, linked as he asked.
        "Warszawikia, tramwar.pl", "https://www.tramwar.pl/tw120naduo.html")),
    ("TRAM", range(3101, 3116), _note(
        "Jeden z piętnastu wagonów kupionych dla linii 9 po remoncie torów w Alejach Jerozolimskich. "
        "Pierwszy kurs z pasażerami: 20 sierpnia 2007. " + _TRAMICUS_SEATS[0],
        "One of fifteen cars bought for line 9 after the tracks on Aleje Jerozolimskie were rebuilt. "
        "First run with passengers: 20 August 2007. " + _TRAMICUS_SEATS[1],
        "Warszawikia, dane.um.warszawa.pl", "https://warszawa.fandom.com/wiki/PESA_120N")),
    # #2004, #2029 and #2035 aren't in the book.
):
    for _n in _numbers:
        # A vehicle's own note wins over its batch's (#1971, the icon's bus).
        if (_kind, _n) not in NOTES:
            NOTES[(_kind, _n)] = _batch_note
            BATCH_NOTED.add((_kind, _n))
# Vehicles whose note already says all czynaczas.pl's remark does, or says it better: the app leaves
# his remark out there (the user, 2026-12-10). Emitted as the note's "coversRemark", which older builds
# ignore. Check his remark (scripts/czynaczas.py's English file) before adding one.
COVERS_REMARK = {("TRAM", 3001), ("TRAM", 3002), ("BUS", 701), ("TRAM", 1388), ("TRAM", 2072),
                 ("TRAM", 3116), ("TRAM", 3117), ("TRAM", 3119)}
# A delivery still arriving, by model id and year, so each vehicle gets the note once the city lists it
# (its numbers aren't known ahead).
YEAR_NOTES = {
    # The 170 diesels ZTM leases to MZA (#63xx). The rails in the floor (Instagram, 2026-12-03) are
    # left out: the source only says mounts.
    ("bus-solaris-urbino-18", 2026): _note(
        "Jeden z przegubowców, które ZTM kupiło także na wypadek kryzysu. W razie klęski żywiołowej "
        "czy wojny da się w nim szybko i bez specjalnych narzędzi zamocować nosze i wozić ludzi na "
        "leżąco. Dlatego jeździ na diesel: pojedzie, nawet gdy zabraknie prądu.",
        "One of the articulated buses ZTM also bought with emergencies in mind. In a natural disaster or "
        "a war it can be fitted quickly, with no special tools, to carry people lying on stretchers. "
        "That's why it runs on diesel: it keeps going even if the power goes out.",
        "infosecurity24.pl",
        "https://infosecurity24.pl/bezpieczenstwo-wewnetrzne/warszawa-kupuje-autobusy-na-trudne-czasy-maja-byc-czescia-systemu-ochrony-ludnosci"),
}
# The three heritage type K cars share their type's story; they are vintage, so not in the loop above.
_BERLINKA = _note(
        "„Berlinka”: te wagony zamówiono dla Warszawy przed wojną, ale po jej wybuchu trafiły do Berlina. "
        "Warszawa odzyskała je jesienią 1945 i od stycznia 1946 woziły pasażerów, aż do listopada 1975.",
        "A “Berlinka”: these cars were ordered for Warsaw before the war, but once it broke out they went "
        "to Berlin. Warsaw got them back in autumn 1945, and they carried passengers from January 1946 "
        "until November 1975.",
        _KMKM, "https://kmkm.waw.pl/k-403/2/")
NOTES |= {("TRAM", _n): _BERLINKA for _n in (403, 445, 446)}
# One vehicle's own story each (picked by the user from build/drafts/note-picks.md, 2026-11-14).
# Pairs that run as one set share their note.
_TRANSPHOTO = "transphoto.org"
_105NG = _note(
    "Jeden z dwóch jedynych wagonów 105Ng zbudowanych od nowa: mają numery fabryczne 1 i 2 (1993) i "
    "jeżdżą razem, jako skład 1424+1423.",
    "One of the only two 105Ng cars ever built new: they carry factory numbers 1 and 2 (1993) and run "
    "together as set 1424+1423.",
    _TRANSPHOTO, "https://transphoto.org/vehicle/8792/")
_THREE_TYPES = _note(
    "Ten skład zmieniał typ już dwa razy: zbudowano go w 1989 jako 105NT, w 2000 przerobiono na 105N-MW, "
    "a w 2013 na 105Ni.",
    "This set has changed type twice: built in 1989 as a 105NT, rebuilt as a 105N-MW in 2000 and as a "
    "105Ni in 2013.",
    _TRANSPHOTO, "https://transphoto.org/vehicle/91664/")
_LAST_N2K = _note(
    "Ostatni skład 105N2k, jaki wszedł do ruchu w Warszawie: 29 kwietnia 2000. Następne stopiątki były "
    "już typu 105N2k/2000.",
    "The last 105N2k set to enter service in Warsaw, on 29 April 2000. The 105s after it were the "
    "105N2k/2000 type.",
    _TRANSPHOTO, "https://transphoto.org/vehicle/94415/")
NOTES |= {
    ("TRAM", 4107): _note(
        "W sierpniu 2026 przez dwa tygodnie woził pasażerów we Wrocławiu: tamtejsze MPK sprawdzało różne "
        "tramwaje przed przetargiem na nawet 160 nowych.",
        "In August 2026 it spent two weeks carrying passengers in Wrocław, where MPK was trying out trams "
        "before tendering for up to 160 new ones.",
        "wroclaw.pl", "https://www.wroclaw.pl/komunikacja/wroclawianie-testuja-warszawskiego-hultaja-zobaczcie-zdjecia"),
    ("BUS", 959): _note(
        "Demonstrator, który zwiedził Europę: Madryt, Kraków, Tallinn i trzy lata w szwajcarskim "
        "Schaffhausen, a w 2026 Rzeszów, Lublin i Dębica, zanim przyjechał do Warszawy.",
        "A demonstrator that has seen Europe: Madrid, Kraków, Tallinn and three years in Schaffhausen, "
        "Switzerland, then Rzeszów, Lublin and Dębica in 2026 before coming to Warsaw.",
        _TRANSPHOTO, "https://transphoto.org/vehicle/560376/"),
    # phototrans: its photos at Transexpo (15 Oct 2026, "official Polish premiere"), and in Grodzisk
    # Mazowiecki and Milanówek on 24-26 Sep (line 17). Transphoto (vehicle 652089) has the same
    # Grodzisk trial, 21-28 Sep. phototrans names the operator PKS Gostynin, transphoto PKS
    # Grodzisk, so the note names only the town (issue #120).
    ("BUS", 960): _note(
        "To właśnie ten egzemplarz Solaris wystawił na oficjalnej polskiej premierze modelu, na targach "
        "Transexpo w Kielcach w październiku 2026. Wcześniej, we wrześniu, jeździł na testach w Grodzisku "
        "Mazowieckim.",
        "This is the very bus Solaris put on show at the model's official Polish premiere, at the Transexpo "
        "fair in Kielce in October 2026. Before that, in September, it ran on trial in Grodzisk Mazowiecki.",
        "phototrans.eu", "https://phototrans.eu/15,994176,0.html"),
    # phototrans vehicle 15,930290 (KRA NL08, later 7979 MSZ and KRA NT05; VIN UA411AE1ZM1016084):
    # built 2024, owned by Wanicki of Mogilany (Irizar's Polish dealer), registered in Spain
    # 17.07.2024 and in Poland 25.09.2024. Trials: MZA 27.09-31.10.2024 (its first), Kalisz Nov 2024,
    # Rzeszów 21.11-9.12.2024 (as #011), Wałbrzych Mar 2026, Świdnica May, UTJ Wołoszka Jul (A 025),
    # Niedyszyna Aug, PWiK Jarosław Aug-Sep, Dębica Sep (#245), Wieliczka from 8 Oct 2026. ZTM's press
    # release (16 Nov 2026, "Irizar ponownie w Warszawie") confirms it's the same bus as in 2024.
    ("BUS", 956): _note(
        "Demonstrator polskiego dealera Irizara, który jeździ od miasta do miasta. Fabrycznie nowy, prosto "
        "z Hiszpanii, zaczął właśnie od Warszawy: jesienią 2024 testowało go MZA, między innymi na linii 178. "
        "Potem był w Kaliszu i Rzeszowie, a w 2026 w Wałbrzychu, Świdnicy, Jarosławiu, Dębicy i Wieliczce, "
        "zanim wrócił do Warszawy.",
        "A demonstrator for Irizar's Polish dealer that goes from town to town. Brand new from Spain, it "
        "started out in Warsaw: MZA tried it in autumn 2024, on line 178 among others. Then came Kalisz and "
        "Rzeszów, and in 2026 Wałbrzych, Świdnica, Jarosław, Dębica and Wieliczka, before it came back to "
        "Warsaw.",
        "phototrans.eu", "https://phototrans.eu/15,930290,13299.html"),
    # Domas's caption on his photo of it at the depot, 1 Dec 2026 (the user's screenshot).
    ("BUS", 9704): _note(
        "Pierwszy z nowych MAN-ów ReloBusu, który wyjechał na miasto: 1 grudnia 2026 opuścił zajezdnię w "
        "Klaudynie o 3:34, a o 4:26 ruszył w pierwszy kurs, na linii 719 z pętli w Lesznie.",
        "The first of ReloBus's new MANs to head out: on 1 December 2026 it left the Klaudyn depot at 3:34 "
        "and set off on its first run at 4:26, on line 719 from Leszno.",
        "phototrans.eu", "https://phototrans.eu/14,1411740,0.html"),
    ("BUS", 5999): _note(
        "Dwudziestotysięczny pojazd w historii Solarisa i zarazem ostatni ze 130 elektrycznych przegubowców "
        "dla Warszawy. Wyjechał na ulice 15 grudnia 2020, na linię 503.",
        "Solaris's 20,000th vehicle ever, and the last of Warsaw's 130 electric articulated buses. It took "
        "to the streets on 15 December 2020, on line 503.",
        "solarisbus.com", "https://solarisbus.com/en/press/20-000th-bus-rolls-off-solaris-production-line-1431"),
    ("TRAM", 3601): _note(
        "We wrześniu 2014 stał na targach InnoTrans w Berlinie jako warszawski Jazz Duo.",
        "In September 2014 it stood at the InnoTrans fair in Berlin as Warsaw's Jazz Duo.",
        _TRANSPHOTO, "https://transphoto.org/articles/4514/"),
    ("TRAM", 3002): _note(
        "Zbudowany w 1998 jako jedyny 116N. W 2005, gdy dyskutowano o powrocie tramwajów na Trakt "
        "Królewski, a konserwator nie zgadzał się tam na sieć, dostał akumulatory. Jeździł na nich na linii 12 "
        "całe odcinki, np. od placu Starynkiewicza do alei Zielenieckiej, ze złożonym pantografem. W 2015 zapaliła się aparatura na jego dachu; wrócił po dwóch "
        "latach z nowymi silnikami i od 2017 jest typu 116Na/3.",
        "Built in 1998 as the only 116N. In 2005, while Warsaw debated bringing trams back to the Royal "
        "Route and the heritage conservator wouldn't allow overhead wires there, it got batteries. On them it "
        "ran whole stretches of line 12, such as pl. Starynkiewicza to al. Zieleniecka, with its pantograph "
        "down. In 2015 the equipment on its roof caught fire; it came back two years later with "
        "new motors, and since 2017 it has been a 116Na/3.",
        _HTP, "https://www.htp.org.pl/konstal-116n-3002-z-tramwajow-warszawskich/"),
    ("TRAM", 3001): _note(
        "Jedyny zbudowany Konstal 112N, prototyp z 1995 roku i jeden z dwóch pierwszych polskich tramwajów z "
        "kawałkiem niskiej podłogi: przy trzecich drzwiach, na 24% długości.",
        "The only Konstal 112N ever built, a 1995 prototype and one of Poland's first two trams with any "
        "low floor: a stretch by the third door, 24% of its length.",
        "pl.wikipedia.org", "https://pl.wikipedia.org/wiki/Konstal_112N"),
    ("TRAM", 1424): _105NG,
    ("TRAM", 1423): _105NG,
    ("TRAM", 2006): _THREE_TYPES,
    ("TRAM", 2007): _THREE_TYPES,
    ("TRAM", 2072): _LAST_N2K,
    ("TRAM", 2073): _LAST_N2K,
    # Black fronts as of 2026 (phototrans photos, the user's check): repaint and this goes stale.
    ("TRAM", 3117): _note(
        "Jeden z dwóch Swingów, które w 2026 wciąż mają czarne czoło, tak jak część pierwszych wagonów z "
        "2010. Pozostałe dostały już czerwone.",
        "One of the two Swings still black-fronted in 2026, like some of the first cars of 2010. The others "
        "have since gone red.",
        _TRANSPHOTO, "https://transphoto.org/vehicle/137769/"),
    ("TRAM", 3119): _note(
        "Jeden z dwóch Swingów, które w 2026 wciąż mają czarne czoło, tak jak część pierwszych wagonów z "
        "2010. Pozostałe dostały już czerwone.",
        "One of the two Swings still black-fronted in 2026, like some of the first cars of 2010. The others "
        "have since gone red.",
        _TRANSPHOTO, "https://transphoto.org/vehicle/139927/"),
    ("BUS", 701): _note(
        "Do końca 2024 jeździł w Mobilisie jako #9230: ostatnią służbę zrobił 31 grudnia 2024. Od 2025 wozi "
        "pasażerów w Łomiankach.",
        "Until the end of 2024 it ran for Mobilis as #9230, working its last duty on 31 December 2024. Since "
        "2025 it has carried passengers in Łomianki.",
        "phototrans.eu", "https://phototrans.eu/15,580036,0.html"),
    ("BUS", 5715): _note(
        "29 listopada 2013 na linii 705 wykonał ostatni pełny kurs Ikarusa w Warszawie. Zjechał wtedy do "
        "zajezdni Stalowa, w której 16 lat wcześniej go zmontowano.",
        "On 29 November 2013, on line 705, it made the last full Ikarus run in Warsaw, then drove into "
        "Stalowa depot, where it had been assembled 16 years earlier.",
        _HTP, "https://www.htp.org.pl/ikarus-280-70e-5715-z-kmkm-warszawa/"),
    ("BUS", 6550): _note(
        "Jeden z zaledwie sześciu zbudowanych Ikarusów 411.08: dwa trafiły do Warszawy, dwa do "
        "Bielska-Białej. Silnik stoi w poprzek i sięga sufitu, więc nie ma tylnej szyby.",
        "One of only six Ikarus 411.08s ever built: two went to Warsaw, two to Bielsko-Biała. Its engine "
        "sits crosswise and reaches the ceiling, so there's no rear window.",
        _HTP, "https://www.htp.org.pl/ikarus-411-08-6550-z-kmkm-warszawa/"),
    ("BUS", 8058): _note(
        "Spośród 30 socjalnych „ogórków” MZK z 1974 roku jako jedyny miał wiśniowe pasy. W latach 80. "
        "uniknął kasacji, a w 1999 KMKM odkupił go od związku zawodowego, który chciał go zezłomować.",
        "Of the 30 staff “ogórki” MZK bought in 1974, it was the only one with cherry stripes. It dodged "
        "scrapping in the 1980s, and in 1999 KMKM bought it from the union that meant to scrap it.",
        _HTP, "https://www.htp.org.pl/jelcz-043-8058-25-lecie-autobusu-w-kolekcji-kmkm-warszawa/"),
    ("TRAM", 5): _note(
        "Tak naprawdę poznaniak: przez 34 lata, do 2004, jeździł w Poznaniu, gdzie w 1983 jako pierwszy 102N "
        "dostał wydzieloną kabinę motorniczego. Zamiast na przetop pojechał do warszawskiego KMKM.",
        "A Poznań tram at heart: it ran there for 34 years until 2004, and in 1983 was the first 102N to get "
        "a closed-off driver's cab. Instead of the scrapyard it went to Warsaw's KMKM.",
        _HTP, "https://www.htp.org.pl/20-lecie-wagonu-102n-5-w-kolekcji-tramwajow-warszawskich/"),
}
# tramwar.pl's facts, in our own words, by its author's leave (mkm101, 2026-11-15: credited notes,
# each linking the page its fact comes from; no copied text, tables or photos). He saw these texts
# first and answered the three questions they raised (build/drafts/tramwar-notes.md). They replace
# the Warszawikia batch notes on #3103 and #3501. #1006's roof breaker joined its piano note (2026-12-03).
_TRAMWAR = "tramwar.pl"
_TW = "https://www.tramwar.pl/"
_FIRST_123N = _note(
    "Pierwsza para 123N: przyjechała 13–14 stycznia 2007, a pasażerów woziła od 24 stycznia na linii 24. "
    "Bez piasecznic i na sztywnych wózkach (jedno i drugie zmieniono w kwietniu), a do tego w jednym "
    "wagonie świeciło się zimne, niebieskawe światło, w drugim ciepłe, żółtawe.",
    "The first 123N pair: they arrived on 13–14 January 2007 and carried passengers from 24 January, on "
    "line 24. No sanders and rigid bogies (both changed in April), and on top of that one car was lit "
    "cold and bluish, the other warm and yellowish.",
    _TRAMWAR, _TW + "tw123n.html")
_FOUR_DOOR_N2K = _note(
    "Zbudowany w 1993 jako 105Nb i w latach 2005–06 przebudowany na 105N2k. Jako jedyne 105N2k ten wagon i "
    "jego para zachowały oryginalne pudło z czterema drzwiami; pozostałe mają trzy.",
    "Built in 1993 as a 105Nb and rebuilt as a 105N2k in 2005–06. This car and its partner were the only "
    "105N2ks to keep the original four-door body; the rest have three doors.",
    _TRAMWAR, _TW + "twmod.html")
_FIRST_NG3 = _note(
    "Pierwszy skład 105Na po remoncie NG III (skończonym w lipcu 2011), z którego wyjeżdżały już w nowych, "
    "żółto-czarno-czerwonych barwach.",
    "The first 105Na set through the NG III overhaul, finished in July 2011, which sent the cars out in the "
    "new yellow, black and red colours.",
    _TRAMWAR, _TW + "tw105na.html")
_FIRST_123N_NG = _note(
    "Pierwszy skład 123N po remoncie NG I z lat 2014–15, po którym wagony wyjeżdżały w żółto-czarno-czerwonych "
    "barwach.",
    "The first 123N set through the NG I overhaul of 2014–15, after which the cars came out in yellow, "
    "black and red.",
    _TRAMWAR, _TW + "tw123n.html")
_SECOND_123N = _note(
    "Druga para 123N, poprawiona po pierwszej: nowe wózki, piasecznice i dodatkowa szyba w ściance kabiny, "
    "żeby motorniczy lepiej widział pierwsze drzwi. Oświetlenie wnętrza znów miała różne w obu wagonach, "
    "tylko odwrotnie niż pierwsza para: ciepłe w pierwszym, niebieskawe w drugim.",
    "The second 123N pair, improved on the first: new bogies, sanders, and an extra pane in the cab "
    "partition so the driver could see the first door better. Its two cars were lit differently again, "
    "just the other way round from the first pair: warm in the first car, bluish in the second.",
    _TRAMWAR, _TW + "tw123n.html")
NOTES |= {
    ("TRAM", 3017): _note(
        "Pierwszy niskopodłogowy tramwaj w Warszawie z piasecznicami. Dostał je jesienią 2004, po serii "
        "poślizgów i zderzeń stoszesnastek, a w ciągu dwóch lat miały je już wszystkie.",
        "Warsaw's first low-floor tram with sanders. It got them in autumn 2004, after a run of skids and "
        "collisions among the 116s, and within two years they all had them.",
        _TRAMWAR, _TW + "tw-piasecznice.html"),
    ("TRAM", 4001): _note(
        "Pierwszy 142N w Warszawie. Przyjechał 13 maja 2021, ale na pasażerów czekał dwa lata: homologację "
        "dostał w lipcu 2022, a odbiory ciągnęły się do maja 2023. Zadebiutował 22 maja 2023 na linii 28.",
        "Warsaw's first 142N. It arrived on 13 May 2021 but waited two years for passengers: type approval "
        "came in July 2022, and acceptance dragged on until May 2023. It made its debut on 22 May 2023, on "
        "line 28.",
        _TRAMWAR, _TW + "tw142n.html"),
    ("TRAM", 3801): _note(
        "Pierwszy 134N. Pasażerów woził od 30 lipca 2015 (linia 13), ale Tramwaje Warszawskie przyjęły go "
        "na stan dopiero 29 października, ponad pół roku po zgłoszeniu do odbioru: tyle trwało usuwanie "
        "niezgodności z zamówieniem.",
        "The first 134N. It carried passengers from 30 July 2015 (line 13), but Tramwaje Warszawskie only "
        "took it onto their books on 29 October, more than six months after it was offered for acceptance: "
        "that's how long it took to fix what didn't match the order.",
        _TRAMWAR, _TW + "tw134n.html"),
    # Also twpiost.html (the Żoliborz first); one link per note, so the page with most of it.
    ("TRAM", 3030): _note(
        "Jedyny wagon 116Na/1, który przyszedł z fabryki z lusterkami ustawianymi z pulpitu motorniczego "
        "(reszta dostała je w latach 2003–04). Był też pierwszym tramwajem z napędem na prąd przemienny na "
        "Żoliborzu (20 maja 2000) i jedynym takim wagonem w tej zajezdni, aż w 2003 przeniesiono go na "
        "Mokotów.",
        "The only 116Na/1 delivered with mirrors the driver adjusts from the desk (the rest got them in "
        "2003–04). It was also Żoliborz depot's first AC-drive tram (20 May 2000), and its only 116 until it "
        "moved to Mokotów in 2003.",
        _TRAMWAR, _TW + "tw116na1.html"),
    ("TRAM", 3103): _note(
        "Latem 2009 przymierzał nowe barwy: 27 lipca wrócił z lakierni z żółtymi burtami i czołami, "
        "czerwonym dachem i ciemnoszarymi drzwiami. Ostatecznie wszystkie 120N dostały barwy czerwono-żółte. "
        + _TRAMICUS_SEATS[0],
        "In summer 2009 it tried on new colours: on 27 July it came back from the paint shop with yellow "
        "sides and ends, a red roof and dark grey doors. In the end every 120N went red and yellow. "
        + _TRAMICUS_SEATS[1],
        "tramwar.pl, dane.um.warszawa.pl", _TW + "tw120n.html"),
    ("TRAM", 3501): _note(
        "Pierwszy raz Swing Duo pojechał w obu kierunkach w nocy z 19 na 20 grudnia 2012: o 1:45 ten wagon "
        "wjechał na nową trasę na Tarchomin, żeby sprawdzić zwrotnice, i w niecałe pięć minut dotarł do "
        "Starych Świdrów. Był też pierwszym Duo z pasażerami (15 października 2012, linia 1).",
        "A Swing Duo first drove both ways on the night of 19–20 December 2012: at 1:45 am this car rolled "
        "onto the new Tarchomin tracks to test the points and reached Stare Świdry in under five minutes. "
        "It was also the first Duo with passengers (15 October 2012, line 1).",
        _TRAMWAR, _TW + "tw120naduo.html"),
    # "All of Warsaw", not just Praga: his answer. #2028 keeps its LEGO note. The modernisation is
    # from tw105ni.html.
    ("TRAM", 2029): _note(
        "Razem z 2028 to pierwszy tramwaj w Warszawie z silnikami prądu przemiennego: od 30 grudnia 1997 "
        "jeździł z Pragi jako nietypowy „105Nz”. Przy modernizacji w sierpniu 2016 wrócił do zwykłych "
        "silników prądu stałego.",
        "With #2028, Warsaw's first tram with AC motors: from 30 December 1997 it ran out of Praga depot as "
        "the odd \"105Nz\". When it was modernised in August 2016 it went back to ordinary DC motors.",
        _TRAMWAR, _TW + "twpiost.html"),
    ("TRAM", 2062): _note(
        "Pierwsza stopiątka z piasecznicami, choć długo uważano, że w stopiątkach nie da się ich zamontować. "
        "Czeskie piasecznice Di-Elcomu dostała próbnie w październiku 2006, a 2066 w grudniu takie od Knorra.",
        "The first 105 with sanders, though it was long thought they couldn't be fitted to 105s. It got "
        "Czech Di-Elcom sanders on trial in October 2006, and #2066 got Knorr ones in December.",
        _TRAMWAR, _TW + "tw-piasecznice.html"),
    ("TRAM", 2066): _note(
        "Jeden z dwóch wagonów, na których w 2006 próbowano piasecznic w stopiątkach (długo uważano, że się "
        "nie da): ten dostał w grudniu piasecznice Knorra, a 2062 dwa miesiące wcześniej czeskie Di-Elcomu.",
        "One of two cars that tried out sanders on a 105 in 2006 (long thought impossible): this one got "
        "Knorr's in December, and #2062 got Czech Di-Elcom ones two months earlier.",
        _TRAMWAR, _TW + "tw-piasecznice.html"),
    ("TRAM", 2136): _FIRST_123N,
    ("TRAM", 2137): _FIRST_123N,
    ("TRAM", 2138): _SECOND_123N,
    ("TRAM", 2139): _SECOND_123N,
    ("TRAM", 2164): _note(
        "Pierwszy 123N, który wyjechał sam, bez pary: w marcu 2012 zabrakło sprawnych pojedynczych wagonów. "
        "Kabinę ma każdy wagon 123N, więc każdy może jeździć solo. Razem z #2165 była to ostatnia para "
        "dostarczona do Warszawy, pod koniec października 2007.",
        "The first 123N to run on its own, without its pair: in March 2012 TW ran short of working single "
        "cars. Every 123N car has a cab, so any of them can run solo. With #2165 it was the last pair "
        "delivered to Warsaw, at the end of October 2007.",
        _TRAMWAR, _TW + "tw123n.html"),
    ("TRAM", 1391): _note(
        "W 1996 rozbity w wypadku, a jego pudło poszło na złom. W 1998 zajezdnia Mokotów złożyła go od nowa: "
        "w nowe pudło 105Na z 1997 włożono aparaturę rozbitego wagonu, więc jeździł jako 105Nb/e w skorupie "
        "105Na, do tego z oknami przesuwnymi, których reszta nie miała.",
        "Wrecked in a 1996 crash, and its body scrapped. In 1998 Mokotów depot built it again: a new 1997 "
        "105Na body with the wrecked car's equipment inside, so it ran as a 105Nb/e in a 105Na shell, and with "
        "sliding windows the others didn't have.",
        _TRAMWAR, _TW + "tw105nbe.html"),
    ("TRAM", 1320): _note(
        "Jeździ pod drugim cudzym numerem. W 1990 przyjechał z fabryki jako #1018: w papierach stary wagon po "
        "przebudowie, a naprawdę zupełnie nowy, bo tamten trafił do Wrocławia. W 2007 podczas naprawy przejął "
        "numer #1320 po tramwaju, który miał wypadek.",
        "It's on its second borrowed number. In 1990 it came from the factory as #1018: on paper an old tram "
        "rebuilt, really a brand new one, because the old one had gone to Wrocław. In 2007, during repairs, it "
        "took the number #1320 from a tram that had been in an accident.",
        _TRAMWAR, _TW + "twpodm.html"),
    ("TRAM", 1374): _note(
        "To dawny tramwaj z Gorzowa Wielkopolskiego, gdzie miał numer 136. W 2009 podczas remontu przejął numer "
        "#1374 po warszawskim wagonie, który miał wypadek.",
        "It used to be a tram in Gorzów Wielkopolski, where its number was 136. In 2009, during an overhaul, it "
        "took the number #1374 from a Warsaw tram that had been in an accident.",
        _TRAMWAR, _TW + "twpodm.html"),
    ("TRAM", 388): _note(
        "W 2010 sieć trakcyjną filmowała tu zwykła kamera JVC, przypięta do żółtej poręczy i skierowana w górę, "
        "w świetlik. Pod spodem wciąż wisiała rączka od statywu.",
        "In 2010 the overhead wires were filmed from here with an ordinary JVC camcorder, clamped to a yellow "
        "handrail and pointed up at the skylight. The tripod handle was still hanging off it.",
        _TRAMWAR, _TW + "u0388-5705.html"),
    ("TRAM", 1386): _FOUR_DOOR_N2K,
    ("TRAM", 1390): _FOUR_DOOR_N2K,
    ("TRAM", 1300): _FIRST_NG3,
    ("TRAM", 1299): _FIRST_NG3,
    ("TRAM", 2156): _FIRST_123N_NG,
    ("TRAM", 2157): _FIRST_123N_NG,
    ("TRAM", 1405): _note(
        "Po remoncie NG III przygotowano go do jazdy solo, ale nigdy tak nie wyjechał. Dlatego, choć jest "
        "drugim wagonem składu 1406+1405, od 2010 ma własne piasecznice.",
        "After its NG III overhaul it was made ready to run on its own, but it never did. That's why, though "
        "it's the second car of set 1406+1405, it has had sanders of its own since 2010.",
        _TRAMWAR, _TW + "tw-piasecznice.html"),
    # The seats are gone today (his answer). The seats themselves: twsiedz105.html.
    ("TRAM", 1381): _note(
        "Urodził się jako 105Nb. Gdy wiosną 2004 przebudowano go na 105Na, dostał nowy pulpit, aparaturę i "
        "napędy drzwi (pasażerowie przestali sami otwierać drzwi), ale siedzenia zostawiono mu wtedy stare, "
        "z 105Nb (dziś już ich nie ma).",
        "It was born a 105Nb. When it was rebuilt as a 105Na in spring 2004 it got a new driver's desk, "
        "electrics and door drives (passengers could no longer open the doors themselves), but kept its old "
        "105Nb seats at the time (they've since gone).",
        _TRAMWAR, _TW + "twstopiatki.html"),
    # KMKM's 1000+1001 are the 1975 cars: his answer.
    ("TRAM", 1000): _note(
        "Razem z 1001 pierwsze 105N w Warszawie: na trasę wyjechały z Woli 13 października 1975. To te same "
        "wagony, które dziś jeżdżą jako zabytki KMKM. Razem z #1001 wystąpił w kremowo-czerwonej "
        "charakteryzacji w filmie „Jack Strong”.",
        "With #1001, Warsaw's first 105Ns: they set out from Wola depot on 13 October 1975. They're the very "
        "cars KMKM runs as heritage trams today. Together with #1001 it ran disguised in cream-and-red livery "
        "in “Jack Strong”.",
        "tramwar.pl, wawkom.waw.pl", _TW + "twpiost.html"),
    ("TRAM", 1001): _note(
        "Razem z 1000 pierwsze 105N w Warszawie: na trasę wyjechały z Woli 13 października 1975. To te same "
        "wagony, które dziś jeżdżą jako zabytki KMKM. Zagrał w filmie Netfliksa „Napad” (2024, zdjęcia na "
        "Kawęczyńskiej), a razem z #1000 wystąpił w kremowo-czerwonej charakteryzacji w „Jacku Strongu”.",
        "With #1000, Warsaw's first 105Ns: they set out from Wola depot on 13 October 1975. They're the very "
        "cars KMKM runs as heritage trams today. It appeared in Netflix's “Justice” (“Napad”, 2024, filmed on "
        "Kawęczyńska), and together with #1000 ran disguised in cream-and-red livery in “Jack Strong”.",
        "tramwar.pl, wawkom.waw.pl", _TW + "twpiost.html"),
}
BATCH_NOTED -= {("TRAM", 3103), ("TRAM", 3501)}
# Tech notes, the user's picks from build/drafts/tech-note-picks.md (2026-12-03). A vehicle has one note,
# but facts combine into it; one link per note, the page with most of it.
_FACE = ("Wygląd przodu wybrali warszawiacy: w ankiecie Tramwajów Warszawskich z 25–30 października 2019 "
         "wygrała trzecia z trzech propozycji, ta z „uśmiechem”.",
         "Warsaw chose its face: in Tramwaje Warszawskie's survey of 25–30 October 2019, the third of three "
         "designs won, the one with a “smile”.")
_140N = ("140N to też pierwszy tramwaj w Warszawie z siedzeniami po dwa z każdej strony przejścia (w członach "
         "skrajnych). Drzwi w środkowym członie są przesunięte względem siebie, żeby naprzeciw każdych było "
         "miejsce do stania, a motorniczy ma dodatkowe lusterka, w których widzi to, co tuż przed czołem.",
         "The 140N was also the first Warsaw tram with seats two by two across the aisle (in the end "
         "sections). The middle section's doors are staggered, so there's standing room facing each pair, "
         "and the driver has extra mirrors to see right in front of the cab.")
_BULWY = ("Na te wagony mówi się „bulwy”, od wypukłej osłony klimatyzatora kabiny motorniczego. Czerwona fala "
          "na burtach jest naklejona, nie namalowana, więc niektóre składy straciły ją przy zdejmowaniu reklam.",
          "These cars are nicknamed “bulwy” (bulbs), after the bulging housing of the cab's air-con. The red "
          "wave on the sides is a sticker, not paint, so some sets lost it when adverts were peeled off.")
_HALF_PANTO = ("Od #1435 wagony 105Nf przychodziły z fabryki z połówkowymi pantografami, opuszczanymi "
               "elektrycznie.",
               "From #1435 on, the 105Nf cars came from the factory with half-pantographs that lower "
               "electrically.")
# The last 105Nf: its own note, so the batch loop below leaves it be.
NOTES[("TRAM", 1456)] = _note(
    _HALF_PANTO[0] + " Ten, ostatni zbudowany 105Nf, jako jedyny wyjechał z fabryki z żółtymi "
    "poręczami; reszta miała czarne (dziś po remontach wszystkie są żółte).",
    _HALF_PANTO[1] + " This one, the last 105Nf built, was the only one to leave the factory with "
    "yellow handrails; the rest had black (since the overhauls, they're all yellow).",
    _TRAMWAR, _TW + "tw105nf.html")
# The 2026 Solarises have cameras for mirrors: MZA's 2023-25 tender specs require them, and photos of
# #1725, #5803, #5812 and #5838 show them. No web page names them.
_NEW_URBINO = ("Nowa generacja elektrycznego Urbino: napęd rozłożono po całym autobusie, więc z tyłu nie ma "
               "„wieży” silnikowej, a wszystkie baterie, ponad {} kWh, leżą na dachu. Nie ma pantografu: "
               "ładuje się tylko z kabla. Zamiast lusterek ma kamery: kierowca patrzy na ekrany przy przednich "
               "słupkach.",
               "The new-generation electric Urbino: the drive is spread through the bus, so there's no engine "
               "tower at the back, and all the batteries, over {} kWh, sit on the roof. There's no pantograph: "
               "it charges by plug only. Instead of mirrors it has cameras: the driver watches screens on the "
               "windscreen pillars.")
_BOCIANY = ("Spotterzy mówią na nie „bociany”. Jeździ na skroplony gaz, a ten da się zatankować tylko w zajezdni "
            "Ostrobramska, więc wszystkie stacjonują właśnie tam.",
            "Spotters call them “bociany” (storks). It runs on liquefied gas, which only Ostrobramska depot can "
            "supply, so they're all based there.")
_AUTOSAN = "https://warszawa.fandom.com/wiki/Autosan_Sancity_18LF_LNG"
_SAME_SET_2082 = _note(
    "Pierwszy tramwaj z rozruchem tyrystorowym, który woził pasażerów z zajezdni Żoliborz: od 26 maja 2001. "
    + _BULWY[0],
    "The first thyristor-controlled tram to carry passengers out of Żoliborz depot, from 26 May 2001. "
    + _BULWY[1],
    _TRAMWAR, _TW + "tw105n2k2000.html")
_SAME_SET_1388 = _note(
    # The red and yellow: phototrans photos of 12 Oct and 19 Dec 2025 (see LIVERIES).
    # The grey interior on twstopiatki was the first #1388 and #1389's, not today's (built 1994).
    "Ma numer po tramwaju tak awaryjnym, że w 1993 wrócił do fabryki, a ta sprzedała go do Grudziądza jako "
    "nowy. Wydało się, gdy spod farby zaczęły przebijać warszawskie numery. Dziś to ostatni liniowy skład w "
    "starych czerwono-żółtych barwach. 17 marca 2025, razem ze składem #1398+#1397, jako pierwszy został "
    "oficjalnie wpisany na stan nowej zajezdni R-5 Annopol.",
    "It has the number of a tram so unreliable that it went back to the factory in 1993, which sold it to "
    "Grudziądz as new. It came out when Warsaw's fleet numbers started showing through the paint. Today it's "
    "the last set in regular service still in the old red and yellow. On 17 March 2025, together with "
    "#1398+#1397, it became the first tram officially assigned to the new R-5 Annopol depot.",
    "tramwar.pl, wawkom.waw.pl", _TW + "twzpz.html")
_SAME_SET_2008 = _note(
    "Pierwszy tramwaj z napędem na prąd przemienny w zajezdni Wola: przebudowany w latach 2000–03 w "
    "zakładach T-3, jeździ stamtąd od marca 2003.",
    "Wola depot's first AC-drive tram: rebuilt at the T-3 works in 2000–03, it has run from there since "
    "March 2003.",
    _TRAMWAR, _TW + "twpiost.html")
NOTES |= {
    ("TRAM", 4202): _note(
        "Razem z #4201 przypłynął z Korei: statek AAL Bangkok wypłynął z Masan 19 kwietnia 2021 i 20 czerwca "
        "dotarł do Gdyni. Tak jak #4201 ma w kabinie dodatkowe miejsce dla instruktora. " + _FACE[0] + " "
        + _140N[0],
        "It came from Korea with #4201: the AAL Bangkok sailed from Masan on 19 April 2021 and reached Gdynia "
        "on 20 June. Like #4201, it has an extra instructor's seat in the cab. " + _FACE[1] + " " + _140N[1],
        _TRAMWAR, _TW + "tw140n.html"),
    ("TRAM", 4209): _note(
        _FACE[0] + " " + _140N[0] + " Około 2024–25 przez rok jeździł z jednego czoła z prowizorycznym "
        "numerem taborowym złożonym ze starych cyfr.",
        _FACE[1] + " " + _140N[1] + " Around 2024–25 it ran for about a year with a makeshift fleet number "
        "pieced together from the old font on one end.",
        "tramwar.pl, wawkom.waw.pl", _TW + "tw140n.html"),
    ("TRAM", 2082): _SAME_SET_2082,
    ("TRAM", 2083): _SAME_SET_2082,
    ("TRAM", 1388): _SAME_SET_1388,
    ("TRAM", 1389): _SAME_SET_1388,
    ("TRAM", 2008): _SAME_SET_2008,
    ("TRAM", 2009): _SAME_SET_2008,
    ("TRAM", 3013): _note(
        "Pierwszy tramwaj z napędem na prąd przemienny w zajezdni Mokotów: od 11 maja 1999.",
        "Mokotów depot's first AC-drive tram, from 11 May 1999.",
        _TRAMWAR, _TW + "twpiost.html"),
    ("TRAM", 3015): _note(
        "Przez lata można go było poznać po dwóch dużych skrzyniach na dachu: na przełomie 2004 i 2005 dostał "
        "próbny napęd z dwoma falownikami zamiast jednego i mógł kawałek przejechać bez sieci, na "
        "akumulatorach. Brakowało do niego części, więc w 2018 go wymieniono.",
        "For years you could tell it by the two big boxes on its roof: in 2004–05 it got a trial drive with "
        "two inverters instead of one, and could go a short way on batteries with no wire. Spare parts ran "
        "out, so it was replaced in 2018.",
        _TRAMWAR, _TW + "tw116na3.html"),
    ("TRAM", 1451): _note(
        "Jeden z dwóch 105Nf (z #1452), w których fabrycznie zamontowano inny rodzaj siedzeń "
        "wandaloodpornych. " + _HALF_PANTO[0],
        "One of two 105Nf cars (with #1452) fitted at the factory with a different vandal-proof seat. "
        + _HALF_PANTO[1],
        _TRAMWAR, _TW + "twsiedz105.html"),
    ("TRAM", 1452): _note(
        "Jeden z dwóch 105Nf (z #1451), w których fabrycznie zamontowano inny rodzaj siedzeń "
        "wandaloodpornych. " + _HALF_PANTO[0],
        "One of two 105Nf cars (with #1451) fitted at the factory with a different vandal-proof seat. "
        + _HALF_PANTO[1],
        _TRAMWAR, _TW + "twsiedz105.html"),
    ("BUS", 1913): _note(
        "Na Dzień Kobiet 2024 jeździł w różowym oklejeniu na linii 222, a prowadziły go wyłącznie kobiety.",
        "For Women's Day 2024 it ran in a pink wrap on line 222, driven only by women.",
        _MZA, "https://www.mza.waw.pl/dzien-kobiet-w-odcieniach-rozu/"),
}
# Batch notes go on every vehicle without a note of its own, so they come after all of those.
for _kind, _numbers, _batch_note in (
    ("TRAM", range(4202, 4286), _note(_FACE[0] + " " + _140N[0], _FACE[1] + " " + _140N[1],
                                      _TRAMWAR, _TW + "tw140n.html")),
    ("TRAM", range(4102, 4119), _note(
        _FACE[0] + " Nad tylnym wózkiem podłoga łagodnie się wznosi, bez stopnia. Ma 42 miejsca siedzące, o 11 "
        "więcej niż dwukierunkowy 140N.",
        _FACE[1] + " Over the rear bogie the floor rises gently, with no step. It seats 42, eleven more than "
        "the two-way 140N.",
        _TRAMWAR, _TW + "tw141n.html")),
    ("TRAM", range(4002, 4021), _note(*_FACE, _TRAMWAR, _TW + "tw142n.html")),
    ("TRAM", range(3602, 3651), _note(
        "Nietypowe czoło, z szybą lekko pochyloną „w złą stronę”, wybrało we wrześniu 2013 po cichu wąskie "
        "grono we władzach miasta. Przez ponad miesiąc trzymano to w tajemnicy, a krytykował je nawet "
        "wiceprezydent od komunikacji. Tłumaczono, że nawiązuje do 102N, choć te w Warszawie nigdy nie "
        "jeździły.",
        "Its odd front, with the windscreen leaning slightly the “wrong” way, was picked quietly in September "
        "2013 by a small circle at city hall. It was kept secret for over a month, and even the deputy mayor "
        "for transport criticised it. It was said to nod to the 102N, though those never ran in Warsaw.",
        _TRAMWAR, _TW + "tw128n.html")),
    ("TRAM", range(3802, 3831), _note(
        "Każde koło wózka napędowego ma własny silnik, a zamiast zwykłych osi są osie portalowe, więc podłoga "
        "jest płaska na całej długości. Superkondensator zbiera energię z hamowania i gdy zabraknie prądu w "
        "sieci, pozwala przejechać jeszcze kilkaset metrów.",
        "Every wheel of a driven bogie has its own motor, and portal axles replace through axles, so the floor "
        "is flat all the way along. A supercapacitor stores braking energy and, if the power goes, can carry "
        "it a few hundred metres.",
        _TRAMWAR, _TW + "tw134n.html")),
    ("TRAM", [*range(3234, 3238), *range(3240, 3296)], _note(
        "Ma dwie pary piasecznic: pierwsze Swingi ślizgały się jesienią, zwłaszcza na początku deszczu, więc "
        "od sierpnia 2012 przychodziły już z drugą parą.",
        "It has two pairs of sanders: the first Swings slipped in autumn, especially as rain began, so from "
        "August 2012 they came with a second pair.",
        _TRAMWAR, _TW + "tw120na.html")),
    ("TRAM", range(2074, 2136), _note(*_BULWY, _TRAMWAR, _TW + "tw105n2k2000.html")),
    ("TRAM", range(1411, 1415), _note(
        "Jeden z czterech 105Nf z oknami przesuwnymi: w następnych wagonach okna już się uchylają.",
        "One of four 105Nf cars with sliding windows: the later ones have tilting windows.",
        _TRAMWAR, _TW + "twstopiatki.html")),
    ("TRAM", range(1435, 1457), _note(*_HALF_PANTO, _TRAMWAR, _TW + "twstopiatki.html")),
    ("BUS", range(1700, 1729), _note(
        _NEW_URBINO[0].format(500), _NEW_URBINO[1].format(500), "solarisbus.com, mza.waw.pl",
        "https://www.solarisbus.com/en/press/more-electric-solaris-buses-for-warsaw-mza-orders-as-many-as-79-vehicles-2351")),
    ("BUS", range(5800, 5850), _note(
        _NEW_URBINO[0].format(700), _NEW_URBINO[1].format(700), "solarisbus.com, mza.waw.pl",
        "https://www.solarisbus.com/en/press/mza-warsaw-expands-electric-fleet-with-50-more-articulated-solaris-buses-2371")),
    ("BUS", range(1411, 1431), _note(
        "Ma na dachu panele słoneczne, które pomagają zasilać oświetlenie, biletomat i wyświetlacze.",
        "Solar panels on its roof help power the lights, the ticket machine and the displays.",
        _HTP, "https://www.htp.org.pl/10-rocznica-dostaw-solarisow-urbino-12-1411-1430-do-mza-warszawa/")),
    # The SiMS post names the Urbino 12 electrics that debuted on 22 Jan 2025, i.e. #1921-1932.
    ("BUS", range(1921, 1933), _note(
        "Liczy pasażerów: czujniki na każdym przystanku zapisują, ile osób wsiadło i wysiadło.",
        "It counts its passengers: sensors log how many got on and off at every stop.",
        "Zakład Elektroniczny SiMS",
        "https://pl.linkedin.com/posts/zak%C5%82ad-elektroniczny-sims_jeste%C5%9Bmy-w-warszawie-nowoczesne-autobusy-activity-7292538606739427328-msdi")),
    ("BUS", range(7885, 7890), _note(
        _BOCIANY[0] + " Ostatnie pięć, z grudnia 2023, dostało dodatkowo kamery czołowe.",
        _BOCIANY[1] + " The last five, from December 2023, also got front-facing cameras.",
        _WIKIA, _AUTOSAN)),
    ("BUS", range(7800, 7885), _note(*_BOCIANY, _WIKIA, _AUTOSAN)),
):
    for _n in _numbers:
        if (_kind, _n) not in NOTES:
            NOTES[(_kind, _n)] = _batch_note
            BATCH_NOTED.add((_kind, _n))
# The colour codes the city's list gets right, by bus. Suburban (L) buses are blue, whole
# models of them (confirmed on the street, 2026-09-28). RAL 1004+3003 is the old yellow and red
# with a red band over the windows (the 2008-09 Urbinos #8890 and #1859 on phototrans,
# 2024): flyingkonstal's scheme list in #95. Today's paint is RAL 1003+3020, and the
# electrics' skyline goes by drive, which HUNT already filters on. Vintage buses share the old
# code but wear their own era's paint, so they're left to their tier.
CITY_PAINTS = {"RAL 5010 (L)": "suburbanBlue", "RAL 1004+3003": "oldYellowRed"}

# Solaris Urbino generations, by bus: emitted as fleet.json's "generations" ({"3": [numbers]}),
# which older builds ignore. From the body phototrans.eu gives each batch ("Solaris Urbino III",
# "IV"; checked 2026-11-09), never from the build year: III and IV were built side by side,
# so MZA's 2015-16 Urbino 18s are still IIIs and Łomianki's 2016 #761 a III next to its 2016
# #774-775 IVs. A spot check of 52 buses' own pages agreed, and photos of #761, #774, #775,
# #1430, #1910, #1911, #5460 and #701 show the right front (IV: one dark panel from the
# windscreen up over the display; III: an upright windscreen under a separate display band). Every number here must be a Solaris; a Solaris missing from it and built
# before IV_FROM gets no generation, and the build prints it. Ranges may cover numbers the book
# doesn't have. SHARED_WITH_SOLARIS are other makes' buses with a listed Solaris's number: fine,
# since only Solaris models look generations up. (KMKM's Ikarus 260 #6306 shares MZA's 2026
# Urbino 18's, which IV_FROM covers, so it's not listed.)
def _span(a, b=None):
    return range(a, (b or a) + 1)


SOLARIS_GENERATIONS = {
    1: [
        # Urbino 15s built in 1999 and 2000 (phototrans; #8731's VIN says 2000 too). phototrans
        # files them under a plain "Solaris Urbino" body, but the II only came in 2002 (Polish
        # Wikipedia, "Solaris Urbino 15"), and #6962's photo shows the I's twin round lamps.
        6962, 8731,
    ],
    3: [
        *_span(1000, 1014), *_span(1040, 1059),                    # MZA Urbino 10, 2010-12
        *_span(1100, 1119), *_span(1400, 1409), *_span(1500, 1519),  # MZA Urbino 12, 2007
        6900,                                                       # ... #1400, now heritage
        *_span(1411, 1430), *_span(1520, 1555), *_span(1850, 1869),  # MZA Urbino 12, 2008-15
        *_span(1901, 1910),                                         # MZA Urbino 12 electric, 2015
        *_span(5201, 5260), *_span(5401, 5460),                     # MZA Urbino 18, 2015-16
        *_span(8100, 8199), 8240, *_span(8800, 8879),               # MZA Urbino 18, 2006-08
        *_span(8201, 8239), *_span(8401, 8440),                     # MZA Urbino 18, 2005
        # MZA's heritage Urbino 18 of 2005: phototrans doesn't list #6923, but Warsaw's first
        # Urbino 18s came in September 2005 (#8401-8403, Warszawikia), and every one of that
        # year's 82xx/84xx is a III there. No photo of #6923 itself.
        6923,
        *_span(8300, 8369), *_span(8500, 8579), *_span(8880, 8899),  # MZA Urbino 18, 2009-11
        *_span(8396, 8399),                                         # MZA Urbino 18 hybrid, 2011
        *_span(8441, 8465), *_span(8580, 8595),                     # MZA Urbino 18, 2013-14
        *_span(738, 753), *_span(754, 761),                         # Łomianki Urbino 12, 2010-16
        781, 782,                                                   # Łomianki Urbino 18, 2015
        701,                                                        # Łomianki Urbino 8.9 LE
        *_span(9311, 9359),                                         # Grodzisk Urbino 12, 2017
    ],
    4: [
        *_span(1700, 1728), *_span(1911, 1932),                     # MZA Urbino 12 electric
        *_span(4300, 4339),                                         # MZA Urbino 12 CNG
        *_span(5800, 5999), 7100,                                   # MZA Urbino 18 electric
        *_span(7700, 7759),                                         # MZA Urbino 18 CNG
        *_span(721, 728), *_span(772, 779),                         # Łomianki Urbino 12 (electric)
        *_span(9901, 9955),                                         # ReloBus Urbino 18 CNG
        # Solaris's Urbino 10,5 electric demonstrator, on trial with MZA: "Solaris Urbino IV" on
        # phototrans (15,994176) and transphoto (vehicle 652089), and the IV front in ZTM's photo.
        960,
    ],
}
GENERATION = {n: g for g, ns in SOLARIS_GENERATIONS.items() for n in ns}
# A Solaris built in IV_FROM or later and not in the list above is a IV: III and IV were built
# side by side until 2017 (Grodzisk's 2017 Urbino 12s are IIIs), but every Solaris in the book
# from 2018 on is a IV. This is how MZA's diesel Urbino 18s of 2026 (#63xx, issue #132) get theirs,
# the first new ones since the IIIs of 2015-16, with a DAF MX-11 and a Voith DIWA
# (_przejazd_techniczny on Instagram, 2026-11-28). Not yet checked against phototrans's body:
# check that #6301's page says "Solaris Urbino IV".
IV_FROM = 2018


def solaris_generation(number, year):
    if (g := GENERATION.get(number)) is not None:
        return g
    return 4 if str(year or "").isdigit() and int(year) >= IV_FROM else None


SHARED_WITH_SOLARIS = set()
assert len(GENERATION) == sum(len(ns) for ns in SOLARIS_GENERATIONS.values()), "a bus in two generations"

# Event wraps: a vehicle dressed for an event between two dates, emitted as fleet.json's
# "wraps" (older builds ignore the key). A row says only that the vehicle *may* be dressed:
# the app awards the wrap on the photo's evidence (Tabor/Core/Wraps.swift), so a wrap that
# came off early is never claimed. Every row needs two sources, or one source and a photo.
# Windows are the dates a source gives, never stretched. `hues` are the wrap's own colours
# (WrapHue names, measured on photos where there's one); `words` what OCR reads off it, never
# something a plain bus's display could show ("CHOPINA": line 175 runs to Lotnisko Chopina);
# `lines` the special lines it alone ran. Radio Kolor (radiokolor.pl, "Na antenie") and MZA
# (mza.waw.pl, ?s=oklej) announce most; czynaczas.pl's specialVehicles via the Wayback Machine.
# Only wraps from Christmas 2026 on (the user, 2026-10-19): a handful of people have photos of
# an older one, and everyone else could never finish the set. The ten sourced wraps from 2021 to
# summer 2026 live on as the tests' fixture (Tests/Fixtures/wraps-2021-2026.json).
# (id, kind, number, from, to, name, Polish name, event, hues, words, lines)
WRAPS = [
    # TW's Instagram reel of 2026-11-27 ("Już w przyszłym tygodniu", "01.12") shows #3227 with the
    # wrap on its side. The city (warszawa19115.pl, "Festive public transport vehicles", 1 Dec 2026)
    # runs the Christmas tram, bus and metro to the end of the year, and czynaczas.pl's special list
    # ends both on 31 Dec. Past years' wraps stayed to 6 Jan: extend it if it's seen dressed later.
    # Red measured on the reel; the lower band reads grey, its lettering is cut off.
    ("tram-3227-xmas-2026", "TRAM", 3227, "2026-12-01", "2026-12-31", "CHRISTMAS 2026", "ŚWIĘTA 2026",
     "christmas", ["red"], [], []),
    # MZA's Instagram reel of 2026-11-30 shows #5913 at the depot, red below the windows with
    # white dots and a Christmas tree on the front, the yellow roof kept; out from 1 Dec (the user).
    # Ends 31 Dec like #3227 (the same city page). "Autobus Św…" in script on the windows is cut
    # off, so no words.
    ("bus-5913-xmas-2026", "BUS", 5913, "2026-12-01", "2026-12-31", "CHRISTMAS 2026", "ŚWIĘTA 2026",
     "christmas", ["red"], [], []),
    # WTP's Instagram story of 2026-12-12 shows #3193's front in the green wrap, and KMKM's shows its
    # side that morning; out between pl. Narutowicza and Centrum from 12 Dec, first to 27 Dec, then
    # extended to 3 Jan (wtp.waw.pl, "Tramwaj Świąteczny pojedzie dłużej i częściej", 14 Dec). The green is a teal that `WrapHue` files under blue and
    # navy: 20-32% of the user's six cut-outs of 12 Dec, with 1% yellow at most. "Wesołych Świąt!" on the roof is no use as words:
    # plain vehicles' displays say it.
    ("tram-3193-xmas-2026", "TRAM", 3193, "2026-12-12", "2027-01-03", "CHRISTMAS 2026", "ŚWIĘTA 2026",
     "christmas", ["green", "red", "blue", "navy"], [], []),
    # Orlen's free Christmas bus with WTP: WTP's Instagram stories of 2026-12-12 show #1911 in Orlen's
    # red with white snowflakes, "Z energią na święta" along the roof, the yellow roof cover kept. The
    # feed had it on line "ŚW" that day. Runs 12-20 Dec (warszawa19115.pl, "Święta w Warszawie 2026").
    # Named for Orlen: it's their ad, not one of the city's own Christmas vehicles (the user's call).
    ("bus-1911-xmas-2026", "BUS", 1911, "2026-12-12", "2026-12-20", "ORLEN CHRISTMAS 26", "ORLEN ŚWIĘTA 26",
     "christmas", ["red"], ["ENERGIĄ NA ŚWIĘTA"], ["ŚW"]),
]


def wraps(models):
    """WRAPS as fleet.json rows, checked against the book."""
    numbers = {(m["kind"], n) for m in models for b in m["batches"] for n in b["numbers"]}
    out = []
    for wid, kind, number, start, end, name, name_pl, event, hues, words, lines in sorted(WRAPS, key=lambda w: w[3]):
        assert (kind, int(number)) in numbers, f"wrap {wid}: no {kind} #{number} in the book"
        assert wid.startswith(f"{kind.lower()}-{number}-") and start <= end, wid
        out.append({"id": wid, "kind": kind, "number": number, "from": start, "to": end, "name": name,
                    "namePl": name_pl, "event": event, "hues": hues, "words": words, "lines": lines})
    assert len({w["id"] for w in out}) == len(out), "duplicate wrap ids"
    return out


def specs(t, kind):
    """A model's specs from the city's row for its type. Trams are all electric: no drive."""
    drive = "hybrid" if t.get("rodzajZasilania") == "Hybryda" else DRIVES.get((t.get("rodzajZasilania"), t.get("zasilanie")))
    s = {
        "length": t.get("dlugosc"), "drive": drive if kind == "BUS" else None,
        "seats": t.get("liczMiejscSiedzacychTab"), "places": t.get("liczMiejscTab"),
        "airCon": t.get("klimatyzacja"), "floor": t.get("podloga") if t.get("podloga") in ("LF", "LE", "HF") else None,
    }
    return {k: v for k, v in s.items() if v is not None} or None


# ---------------------------------------------------------------- build

CARRIERS = {
    "Miejskie Zakłady Autobusowe": "MZA",
    "Tramwaje Warszawskie": "Tramwaje Warszawskie",
    "Komunikacja Miejska Łomianki": "KM Łomianki",
    "PKS Grodzisk Mazowiecki": "PKS Grodzisk",
    "Przewóz Osób Dariusz Średnicki": "Średnicki",
    "Przewozy autokarowe Krzysztof Grygiel": "Grygiel",
    "ReloBus Transport Polska": "ReloBus",
}


# ZTM lists factory type codes; spotters know the marketing names. The code stays
# visible as `code` on the model page.
DISPLAY_NAMES = {
    ("MAN", "A21"): "MAN Lion\u2019s City CNG",
    ("MAN", "A23"): "MAN Lion\u2019s City G",
    ("MAN", "A37"): "MAN Lion\u2019s City Hybrid",
    ("MAN", "Lion's City 18 Hybrid"): "MAN Lion\u2019s City 18 Hybrid",
    ("Mercedes-Benz", "628"): "Mercedes-Benz Conecto G",
    ("Mercedes-Benz", "628B01"): "Mercedes-Benz Conecto",
    ("Mercedes-Benz", "628B02"): "Mercedes-Benz Conecto G",
    ("Solaris", "Urbino 18E"): "Solaris Urbino 18 electric",
    ("Solaris", "Urbino 12E"): "Solaris Urbino 12 electric",
    ("Solaris", "Urbino 18H"): "Solaris Urbino 18 hybrid",
    ("Solaris", "Urbino 18CNG"): "Solaris Urbino 18 CNG",
    ("Solaris", "Urbino 12CNG"): "Solaris Urbino 12 CNG",
    # #701, ex-Mobilis #9230, built 2016: an Urbino 8,9 LE (phototrans; czynaczas agrees).
    # "Alpino 8.X" is ZTM's label, the name Solaris dropped for it.
    ("Solaris", "Alpino 8.X"): "Solaris Urbino 8.9 LE",
    ("Autosan", "M18LF"): "Autosan Sancity 18LF",
    ("Solbus", "SM18"): "Solbus Solcity 18",
    ("Solbus", "SM12"): "Solbus Solcity 12",
    ("Scania", "M323"): "Scania CityWide",
    ("Otokar", "LA16SR2BX"): "Otokar Vectio C",
    ("Otokar", "Kent C LF Mild Hybrid"): "Otokar Kent C Hybrid",
    ("Otokar", "Vectio C Mild Hybrid"): "Otokar Vectio C Hybrid",
    ("Güleryüz", "GD272"): "Güleryüz Cobra GD272",
    ("Yutong", "U12-B"): "Yutong U12",
    ("Isuzu", "B120"): "Isuzu Citiport 12",
    # ZTM puts the whole name in the make column.
    ("Procity 12 M", ""): "BMC Procity 12LF",
    # Minibuses Mercus builds on a Mercedes-Benz Sprinter chassis (phototrans.eu).
    ("Mercus", "906BB62"): "Mercus MB Sprinter City",
    # The same Mercus City body on a MAN TGE 6.180 (phototrans.eu).
    ("Mercus", "SYN2Z"): "Mercus MAN TGE City",
    # Háček on screen only; the id slug has no Š.
    ("Skoda", "706 RTO"): "Škoda 706 RTO",
    ("Ursus", "CS2"): "Ursus City Smile",
    ("HRC", "140N"): "Hyundai Rotem 140N",
    ("HRC", "141N"): "Hyundai Rotem 141N",
    ("HRC", "142N"): "Hyundai Rotem 142N",
    ("HCP", "123N"): "Cegielski 123N",
    ("Konstal", "105N"): "Konstal 105Na",
    # Split by SPLIT below into TW's three types (tramwar.pl/twstat.html).
    ("Alstom Konstal", "105Ni"): "Konstal 105Ni",
    ("Alstom Konstal", "105N2k"): "Konstal 105N2k",
    ("Alstom Konstal", "105N2k/2000"): "Konstal 105N2k/2000",
    ("Alstom Konstal", "116N"): "Alstom 116Na",
    # Split by SPLIT below; names per Warszawikia.
    ("Pesa", "120N"): "Pesa 120N Tramicus",
    ("Pesa", "120Na"): "Pesa 120Na Swing",
    ("Pesa", "120NaDuo"): "Pesa 120NaDuo Swing Duo",
    ("Pesa", "128N"): "Pesa 128N Jazz Duo",
    ("Pesa", "134N"): "Pesa 134N Jazz",
    ("Linke-Hoffmann", "Lw"): "Linke-Hofmann Lw",
    ("Gdańska Fabryka Wagonów / WIwK", "K"): "Gdańsk type K",
    ("Gdańska Fabryka Wagonów", "Bergmann"): "Gdańsk Bergmann",
    ("Waggonfabrik Wismar", "S2D"): "Wismar S2D",
    ("Credé/Düwag", "4EGTw"): "Credé/Düwag 4EGTw",
}


# Tourist-line and museum stock: out on summer weekends (tram lines T and 36, bus
# line 100) or only for special events, never on regular routes. The app tags these
# VINTAGE and leaves them out of the "% of fleet" total. Checked 2026-09-22 against
# kmkm.waw.pl/wlt-2026 and live tracking (api.zbiorkom.live).
VINTAGE = {
    "tram-falkenried-a", "tram-linke-hoffmann-lw", "tram-lilpop-c", "tram-warsztaty-glowne-w",
    "tram-gdanska-fabryka-wagonow-wiwk-k", "tram-konstal-n",
    "tram-konstal-4n", "tram-konstal-13n", "tram-konstal-102n",
    "bus-ikarus-260", "bus-ikarus-280", "bus-solaris-urbino-15",
}

# Vintage vehicles filed under a regular model in the ZTM database: split out into a
# vintage model of their own. KMKM-owned 105Na sets (kmkm.waw.pl/tramwaje-lista), and #1006,
# TW's wood-panelled promotional car: a works car since 2012, out for hire and line T, never
# on regular routes (tramwar.pl/tw1006.html; the city's list gives it a type of its own).
VINTAGE_NUMBERS = {
    ("TRAM", "Konstal", "105N"): {1000, 1001, 1006, 1251, 1252},
    # MZA's own heritage buses sit in the 69xx range (with the Ikarus and Urbino 15). #6900 is
    # the 2007 Urbino 12 #1400, renumbered after its last run on 18.09.2026 (phototrans.eu).
    ("BUS", "MAN", "A23"): {6922},
    ("BUS", "Solaris", "Urbino 18"): {6923},
    ("BUS", "Solaris", "Urbino 12"): {6900},
}

# Trams that run as two coupled cars, each with its own fleet number. The live feed reports a
# set once, under one car's number (usually the even one), so the other car is never in it.
# Konstal 105Na: Warszawikia writes its sets as pairs (1000+1001, 1252+1251). 105N2k/2000: sets
# like 2084+2085, and 31 of its cars are cab-less trailers that never run alone. Cegielski 123N:
# "all 30 cars coupled in 15 sets" (Warszawikia). In the live feed (checked for issue #23), 46 of
# 47 running 105Na numbers were even, 44 of 44 105N2k and 10 of 10 123N; single-car models split
# about half and half.
# The vintage N/4N trailers are TRAILERS below, not sets. The vintage 105Nas aren't COUPLED:
# their FIXED_SETS pair the KMKM's cars, and #1006 runs alone (its partner #1007 was scrapped
# in 2011).
COUPLED = {
    "tram-konstal-105n", "tram-alstom-konstal-105ni", "tram-alstom-konstal-105n2k",
    "tram-alstom-konstal-105n", "tram-hcp-123n",
}

# Sets that always run together: the KMKM's 105Na sets (kmkm.waw.pl/tramwaje-lista) and the
# 13N "żaba" pair on tourist line 36 (kmkm.waw.pl/wlt-2026). A set in a model that isn't in
# COUPLED marks only its own two cars as coupled.
FIXED_SETS = [(1000, 1001), (1252, 1251), (821, 818)]

# Vintage trailers with no motor of their own: ND #1620 and 4ND #1811 (kmkm.waw.pl/tramwaje-lista;
# ZTM files both under "Konstal N"). They're hitched behind whichever motor car runs that day:
# Warszawikia has K #403 + 4ND, 4Nj + 4ND and 4Nj + ND on line W, so there are no fixed pairs.
# TOWING are the models whose cars pull them (issue #33). Emitted as "trailers" on the model that
# holds them and "tows" on the towing models; older app versions ignore both keys.
TRAILERS = {1620, 1811, 506}  # 506: Kraków's S2D, a guest (GUEST_TRAMS)
TOWING = {"tram-konstal-n", "tram-konstal-4n", "tram-gdanska-fabryka-wagonow-wiwk-k"}

# Preserved buses that aren't in the ZTM database at all: the KMKM club's collection
# (kmkm.waw.pl/autobusy-lista, 2026-09-22) plus MZA heritage buses on tourist line 100
# in 2026 (kmkm.waw.pl/wlt-2026). (make, model, number, owner, build year from the
# club's page for each bus; None where it gives none). Makes/models match the ZTM
# spelling where a model already exists, so they join it.
EXTRA_VINTAGE_BUSES = [
    ("Chausson", "AH 48", 395, "KMKM", 1950),
    ("Jelcz", "272 MEX", 1816, "KMKM", 1972),
    ("Jelcz", "272 MEX", 1983, "KMKM", 1977),
    ("Berliet", "PR100", 3873, "KMKM", 1980),
    ("Ikarus", "260", 289, "KMKM", 1982),
    ("Ikarus", "260", 6306, "KMKM", 1993),
    ("Ikarus", "280", 646, "KMKM", 1981),
    ("Ikarus", "280", 691, "KMKM", 1981),
    ("Ikarus", "280", 2600, "KMKM", 1987),
    ("Ikarus", "280", 5715, "KMKM", 1997),
    ("Ikarus", "280", 5741, "MZA", None),
    ("Ikarus", "405", 6454, "KMKM", 1994),
    ("Ikarus", "411", 6550, "KMKM", 1995),
    ("Ikarus Zemun", "IK-160P", 70504, "KMKM", 1987),
    # Not in the book, per the club's own pages: Jelcz PO1 #618 is a trailer towed behind
    # the 272 MEX ("Przepisy zabraniają przewozu osób… w przyczepach"), and Jelcz PAT-4
    # #643 is the MZK breakdown vehicle ("ogórkowe pogotowie"), 4+2 seats, later a snow plow.
    ("Jelcz", "043", 8058, "KMKM", 1974),
    ("Jelcz", "043", 8081, "KMKM", 1986),
    ("Jelcz", "M11", 95, "KMKM", 1987),
    ("Jelcz", "L11", 90904, "KMKM", 1989),
    ("Jelcz", "PR110M", 4617, "KMKM", 1991),
    ("Jelcz", "PR110U", 5299, "KMKM", 1978),
    ("Jelcz", "120MM/1", 4340, "KMKM", 1993),
    ("Jelcz", "M121M", 4891, "KMKM", 1998),
    ("Jelcz", "M121I/4", 4942, "MZA", None),
    ("San", "H-100A", 8082, "KMKM", 1972),
    ("San", "H-100B", 160, "KMKM", 1973),
    ("Solaris", "Urbino 15", 8731, "KMKM", 2001),
    # Newer arrivals the club's site list (articles 2017–18) predates. The Škoda is theirs
    # per the club's own article "Premiera Škody RTO": bought 2023 from a collector, back
    # to its 1972 factory state, carrying passengers from May 2026 (photos named 8084);
    # phototrans agrees on the number. The AP-02 — the 1960s Warsaw articulated ogórek,
    # 130 of them 1964–69 (club's "Jelczańskie przegubowce") — is placed at KMKM since 2019
    # by phototrans alone, and no source gives this one's build year.
    ("Skoda", "706 RTO", 8084, "KMKM", 1972),
    ("Jelcz", "AP-02", 2012, "KMKM", None),
    # MZA's own heritage buses on line 100 (issue #36; build years from wawakom.pl). The 1932
    # Somua is left out: it has no fleet number, so it can't be caught.
    ("Jelcz", "M181M", 6971, "MZA", 1999),
    ("Neoplan", "N4020td", 6960, "MZA", 1999),
]


# Heritage trams other cities lent Tramwaje Warszawskie for 2026, the 160th year of Warsaw's
# trams: on tourist lines T and 36 in summer, on line M on 5–6 December, and in the parade from
# R-3 Mokotów on 12 December (terazwarszawa.pl, 3 and 5 Dec 2026; kmkm.waw.pl, 24 Jun 2026;
# pulsgdanska.pl, 13 Aug 2026). Neither of ZTM's lists has them. The app tags them VINTAGE, like
# Warsaw's own, and says where each is from (fleet.json's "guests", by number; older apps ignore
# it). The batch's operator is the owner, and the depot is left empty, so the book shows the
# owner where a depot would be. A guest of a type Warsaw already has joins that model.
# Never remove a row once the car has gone home: people who caught it keep it in their book, and
# the book only shows what fleet.json still has. Add the day it left to GUESTS_GONE instead.
# (make, model, number, owner, build year, home city in English, and in Polish as "z …" needs it.)
GUEST_TRAMS = [
    # Built in 1927 in Gdańsk, GAiT's oldest electric tram, restored in 2025; at R-3 Mokotów since
    # 12 August 2026, to stay until the end of the year.
    ("Gdańska Fabryka Wagonów", "Bergmann", 266, "GAiT", 1927, "Gdańsk", "Gdańska"),
    # "Helmut": built for Düsseldorf in 1957, in Poznań from 2000, here since May 2026.
    ("Düwag", "GT6", 2513, "MPK Poznań", 1957, "Poznań", "Poznania"),
    # The "Duży Szczeciniak": Kraków's replica of a 1930 Wismar trailer, finished in 2024
    # (psmkms.krakow.pl). No motor: a Warsaw 4Nj pulls it (#838 on line M, 5–6 Dec 2026).
    ("Waggonfabrik Wismar", "S2D", 506, "MPK Kraków", 2024, "Kraków", "Krakowa"),
    # Wrocław's blue 105Na, in the parade. Filed as ZTM files Warsaw's own 105Nas, so it joins
    # the vintage 105Na. No source gives its build year.
    ("Konstal", "105N", 2558, "MPK Wrocław", None, "Wrocław", "Wrocławia"),
]
GUESTS = {number: (home, home_pl) for _, _, number, _, _, home, home_pl in GUEST_TRAMS}


def guest(number):
    """fleet.json's entry for a guest: where it's from, and the day it went back, once it has."""
    home, home_pl = GUESTS[number]
    return {"home": home, "homePl": home_pl, **({"gone": GUESTS_GONE[number]} if number in GUESTS_GONE else {})}


NOTES |= {
    ("TRAM", 266): _note(
        "Najstarszy zachowany gdański tramwaj elektryczny, zbudowany w 1927. Woził pasażerów w Gdańsku do "
        "1973, a w 2025 odzyskał pierwotny wygląd. Do Warszawy przyjechał na lawecie 12 sierpnia 2026: to "
        "jego pierwsza tak daleka podróż.",
        "Gdańsk's oldest surviving electric tram, built in 1927. It carried passengers there until 1973 and "
        "got its original look back in 2025. It reached Warsaw on a low-loader on 12 August 2026: its first "
        "trip this far from home.",
        "pulsgdanska.pl",
        "https://pulsgdanska.pl/wiadomosci-gdansk/ten-tramwaj-ma-99-lat-wlasnie-ruszyl-z-gdanska-w-niezwykla-podroz/Mtuetq8JyATqKwn6ddal"),
    ("TRAM", 2513): _note(
        "Zbudowany dla Düsseldorfu. W 2000 trafił do Poznania i jeździł tam liniowo przez 13 lat, a dziś jest "
        "tramwajem historycznym. Latem 2026 woził pasażerów na warszawskiej linii 36. Takie tramwaje nigdy "
        "wcześniej nie jeździły po Warszawie, więc tutejsi motorniczy przeszli najpierw szkolenie.",
        "Built for Düsseldorf. It went to Poznań in 2000 and ran in regular service there for 13 years, and is "
        "a heritage tram now. In summer 2026 it carried passengers on Warsaw's line 36. Warsaw had never run "
        "a tram like it, so its drivers were trained on it first.",
        "transinfo.pl",
        "https://transinfo.pl/infotram/poznanski-helmut-przyjechal-do-warszawy-historyczny-duwag-gt6-wyjedzie-na-linie-turystyczna-36/"),
    ("TRAM", 506): _note(
        "Replika doczepy S2D, „dużego szczeciniaka”, jakie fabryka w Wismarze budowała w 1930 dla Szczecina. "
        "Kraków odtworzył ją w wersji powojennej szczecińskiej i pokazał w maju 2024 w zajezdni Podgórze. "
        "Nie ma silnika: w Warszawie ciągnie ją wagon 4Nj.",
        "A replica of an S2D, the “big Szczecin” trailer the Wismar works built for Szczecin in 1930. Kraków "
        "rebuilt it as it looked in post-war Szczecin and showed it at Podgórze depot in May 2024. It has no "
        "motor: in Warsaw a 4Nj pulls it.",
        "psmkms.krakow.pl", "https://psmkms.krakow.pl/tramwaje/tramwaje-historyczne-w-krakowie/4397-wismar-506"),
    ("TRAM", 2558): _note(
        "Granatowa stopiątka z MPK Wrocław: w sierpniu 2026 przyjechała na Wolę w ramach wymiany za "
        "warszawskiego Hyundaia #4107. Wcześniej zagrała w serialu Netfliksa „Wielka woda” (2022), z "
        "historyczną wpadką, bo w 1997 wrocławskie tramwaje były jasnoniebieskie, nie granatowe.",
        "A dark-blue 105Na from MPK Wrocław: in August 2026 it came to Wola depot on loan in exchange for "
        "Warsaw's Hyundai #4107. Earlier it appeared in Netflix's “High Water” (“Wielka woda”, 2022), an "
        "anachronism since Wrocław's trams in 1997 were light blue, not dark blue.",
        _WAWKOM, _WK + "1178531#p1178531"),
}
# Vintage vehicles whose number collides with a regular batch (#1983 is also a Yutong U12).
VINTAGE_NOTES = {
    ("BUS", 1983): _note(
        "Najbardziej filmowy „ogórek” w Polsce: zagrał m.in. w „Jacku Strongu”, „Sztuce kochania” i jako "
        "główny pojazd w „Czerwonym Pająku”, mimo że akcja tego ostatniego nie toczy się w Warszawie.",
        "Poland's most ubiquitous film “ogórek”: it appeared in “Jack Strong”, “The Art of Loving” (“Sztuka "
        "kochania”), and as the main bus in “The Red Spider” (“Czerwony Pająk”), even though that film isn't "
        "set in Warsaw.",
        _WAWKOM, _WK + "1030421#p1030421"),
}

# Ids for guests whose make doesn't slug well ("Düwag" would be "d-wag").
GUEST_IDS = {("Düwag", "GT6"): "tram-duwag-gt6"}
# Guests back home, by number: the day each left Warsaw. The app then says it's gone back.
GUESTS_GONE = {}


# Tramwaje Warszawskie's works cars: measurement, transport, welding and universal cars,
# mostly rebuilt from withdrawn K and 13N trams. Neither of ZTM's lists has them as such (#1315
# and #2400 are still listed as passenger cars, RETIRED below; #2112 and #2113 are also 105N2k
# numbers), so they're all added by hand from tramwar.pl/twgosp.html (checked 2026-10-08). The
# app tags them WORKS: catchable and in the book, but outside the fleet % and the rarity tiers.
# They go under fleet.json's "worksModels", not "models": app builds from before works cars
# read only "models", so they don't see them at all (rather than as something they'd mislabel).
# Each job and type is a model of its own, named spotter-style: the type, then the job
# ("Gdańsk type K welding car"), so the name says both what it was built from and what it does.
# Left out: the two shunters (#1, #2), which never leave the T-1 yard, and the motorless
# trailers. The cars with a code for a number are in CODED_WORKS. #407 stays VINTAGE and
# #1006 in the vintage 105Na, as both run for the public. "402" and "2412" are the second cars
# to carry those numbers (402" on the page).
# (make, model, number, build year, depot: R- depots as the city writes them, T-1 the traction
# power and track unit, T-3 the tram repair works, CLET TW's electrical lab; then the job, a key
# of WORKS_JOBS.)
WORKS_TRAMS = [
    ("Konstal", "13N", 388, 1967, 'T-1 "ZETiT"', "measuring"),
    ("Konstal", "13N", 12, 1962, 'R-2 "Praga"', "transport"),
    ("Konstal", "13N", 53, 1964, 'R-4 "Żoliborz"', "transport"),
    ("Konstal", "13N", 402, 1968, 'R-1 "Wola"', "transport"),
    ("Konstal", "13N", 2412, 1969, 'R-3 "Mokotów"', "transport"),
    ("Gdańska Fabryka Wagonów / WIwK", "K", 2400, 1940, 'R-4 "Żoliborz"', "transport"),
    ("Gdańska Fabryka Wagonów / WIwK", "K", 2407, 1940, 'T-3 "ZNT"', "transport"),
    ("Gdańska Fabryka Wagonów / WIwK", "K", 2112, 1940, 'T-1 "ZETiT"', "welding"),
    ("Gdańska Fabryka Wagonów / WIwK", "K", 2113, 1940, 'T-1 "ZETiT"', "welding"),
    ("Gdańska Fabryka Wagonów / WIwK", "K", 2002, 1940, 'R-1 "Wola"', "work"),
    ("Gdańska Fabryka Wagonów / WIwK", "K", 2406, 1940, 'T-3 "ZNT"', "work"),
    ("Konstal", "105N", 1315, 1990, 'R-5 "Annopol"', "work"),
    # The 105N/LAB (tramwar.pl/tw-laboratorium.html).
    ("Konstal", "105N", 1022, 1975, "CLET", "laboratory"),
    # Built new by ZPS Stargard in 2015, snowploughs in winter (tramwar.pl/tw-uniwersalne.html).
    # All six belong to T-1, but the page gives two pairs a home: #9001-9002 on Praga depot's grounds,
    # #9003-9004 on Mokotów's (seen there by the user, 2026-12-12). It names none for the other two.
    *[("ZPS Stargard", "4NA-DT", n, 2015, 'R-2 "Praga"', "universal") for n in (9001, 9002)],
    *[("ZPS Stargard", "4NA-DT", n, 2015, 'R-3 "Mokotów"', "universal") for n in (9003, 9004)],
    *[("ZPS Stargard", "4NA-DT", n, 2015, 'T-1 "ZETiT"', "universal") for n in (9005, 9006)],
]
# Job -> what follows the type in the model's name, in English and Polish (tramwar.pl's own
# words for the Polish; 388 has its job painted on its side).
WORKS_JOBS = {
    "measuring": ("overhead line measuring car", "wagon pomiarowy sieci trakcyjnej"),
    "transport": ("transport car", "wagon transportowy"),
    "welding": ("welding car", "wagon spawalniczy"),
    "work": ("work car", "wagon roboczy"),
    "laboratory": ("laboratory car", "wagon-laboratorium"),
    "universal": ("universal works car", "wagon uniwersalny"),
    "tamping": ("tamper", "podbijarka"),
    "grinding": ("rail grinder", "szlifierka"),
}

# Works cars with a code painted on instead of a number (tramwar.pl/twgosp.html, checked
# 2026-10-10). The camera can't read them, so the app asks for the code when it finds no number.
# Each is stored as `coded_number(code)` and goes under fleet.json's "codedWorksModels": builds
# from before codes would show those numbers as digits. S-9 and S-11 join the K work and welding
# cars there; P1 is a Plasser & Theurer "Metropolitan" PT 08-16 M (tw-plasser.html), S1 a
# Windhoff SF 50, here since October 2006 and S1 since 2008 (tw-windhoff.html).
# (make, model, code, build year, depot, job.)
CODED_WORKS = [
    ("Gdańska Fabryka Wagonów / WIwK", "K", "S-9", 1940, 'T-1 "ZETiT"', "work"),
    ("Gdańska Fabryka Wagonów / WIwK", "K", "S-11", 1940, 'T-1 "ZETiT"', "welding"),
    ("Plasser & Theurer", "PT 08-16 M", "P1", 1989, 'T-1 "ZETiT"', "tamping"),
    ("Windhoff", "SF 50", "S1", 2006, 'T-1 "ZETiT"', "grinding"),
]
CODE_SYMBOLS = "-0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
CODE_BASE = 1_000_000_000


def coded_number(code):
    """'S-9' -> the number it's kept under, as FleetNumber does in Tabor/Core/Fleet.swift."""
    n = 0
    for ch in code.upper():
        n = n * (len(CODE_SYMBOLS) + 1) + CODE_SYMBOLS.index(ch) + 1
    return CODE_BASE + n


def is_coded(number):
    return number > CODE_BASE


def code_of(number):
    """coded_number's way back: 1000043369 -> 'S-9'."""
    n, chars = number - CODE_BASE, []
    while n > 0:
        n, digit = divmod(n, len(CODE_SYMBOLS) + 1)
        chars.append(CODE_SYMBOLS[digit - 1])
    return "".join(reversed(chars))


# ZTM files some vehicles of one type under a different make/model string; live tracking
# shows they're the same type, so they join it: (kind, make, model) -> (make, model).
MERGE = {
    ("TRAM", "Alstom Konstal", ""): ("Alstom Konstal", "105N"),  # #2011, #2013: 105N2k
    ("TRAM", "Konstal", "116N"): ("Alstom Konstal", "116N"),     # #3002-3004: 116Na
    ("BUS", "Iveco", "CBLE4/00"): ("Iveco", "Crossway LE"),       # #39533: CBLE is the Crossway LE's factory code
}

# Single vehicles ZTM files under another type: (kind, number) -> (make, model). The 105Ni
# sets 1364+1363, 1390+1386, 2006+2007 and 2008+2009 have the same rebuild as the 105Ni cars
# filed as Alstom Konstal (1391, 2010-2023), but ZTM calls them plain Konstal (tramwar.pl
# twstat.html, tram105n2k.html). Their catches move with them (`formerly`).
RETYPE = {("TRAM", str(n)): ("Alstom Konstal", "105N") for n in (1363, 1364, 1386, 1390, 2006, 2007, 2008, 2009)}

# The 105Ni rebuilds of 2012-2017 (tramwar.pl/tram105n2k.html, the type of every set, 2026-10-11).
NI_105 = {1363, 1364, 1386, 1390, 1391, 1392, *range(2006, 2024), 2028, 2029, 2038, 2039}


# ZTM files some different types under one make/model string; these split them by number:
# (kind, make, model) -> [(numbers, model, id)], plus a make when the part has another maker.
# Each part names its id, since one of them keeps the id the whole family had (the biggest,
# so most catches stay put) and the others can't take the slug that's left. The app moves
# catches to the part that has their number (`formerly` in fleet.json).
SPLIT = {
    # The 15 original 120Ns, the 180 Swings and the 6 two-way Swing Duos (Warszawikia; the
    # city's list has them as types of their own: 31.82 m, 30.12 m, and 30.12 m with 28 seats).
    ("TRAM", "Pesa", "120N"): [
        (range(3101, 3116), "120N", "tram-pesa-120n-tramicus"),
        (range(3116, 3296), "120Na", "tram-pesa-120n"),
        (range(3501, 3507), "120NaDuo", "tram-pesa-120naduo"),
    ],
    # #2204 is a W tower car built by the Warsztaty Główne in 1928, not a Lilpop C (issue #33;
    # kmkm.waw.pl/w-2204-2, transphoto.org). A museum car since 1996, at R-3 Mokotów since 2018.
    ("TRAM", "Lilpop", "C"): [
        ({257}, "C", "tram-lilpop-c"),
        ({2204}, "W", "tram-warsztaty-glowne-w", "Warsztaty Główne"),
    ],
    # ZTM has one type; TW has three (tramwar.pl/twstat.html: 28 105Ni, 43 105N2k, 62
    # 105N2k/2000; issue #83). The 105N2k/2000 are the 2001 deliveries; the 105Ni were
    # rebuilt from 105N2ks and older 105Ns.
    ("TRAM", "Alstom Konstal", "105N"): [
        (NI_105, "105Ni", "tram-alstom-konstal-105ni"),
        (set(range(2024, 2074)) - NI_105, "105N2k", "tram-alstom-konstal-105n2k"),
        (range(2074, 2136), "105N2k/2000", "tram-alstom-konstal-105n"),
    ],
}


# Where the ZTM database lags behind the street (per Warszawikia, 2 Sep 2026):
# Mobilis's new Otokars run since 1 Sep 2026 but aren't listed yet, and its MAN Lion's
# City Hybrids (#9501-9561) were retired in 2026 but are still listed. MZA's second
# batch of 30 Yutong U12s (#1940-1969, R-1 Woronicza) runs since 3 Sep 2026 (per
# Warszawikia, 25 Sep 2026; 13 of them seen live that day). New Solaris Urbino 18
# electrics are coming in at R-2 Kleszczowa as #58xx (MZA ordered 50 for 2H 2026);
# only the numbers seen live (2026-09-25, and 10 more on 2026-09-27) are listed, not
# the whole assumed range.
# Since 2026-09-28 the city's list has most of these, and its rows win, so the entries retire
# themselves. Keep them anyway: they're how the city's rows of a type ZTM's scrape lacks
# (the Otokar Kent C) find their model.
# MZA's new Solaris Urbino 12 electrics (#17xx, 2026): the city files them under a type of
# their own (idMarki 5956) and listed 4 on 2026-10-22, all at R-4 Stalowa; phototrans had 21
# that day (issue #104). The depot of the other 17 is assumed from those 4. #1700 (WX 3400F on
# phototrans) came up on the live feed on 2026-11-20, on line 204 (issue #126), and #1703
# (WX 3403F), #1706 (WX 3406F) and #1710 between 24 and 26 November (issue #128), and #1708
# (WX 3408F), #1709 and #1717 on 27 November (issue #131). #1707 (WX 3407F) never reaches the feed
# (its GPS has failed from the start) but ran on line 197 on 9 December (Wawkom), so it's in too.
# ReloBus's new Otokar Vectio C mild hybrids (#9001-9054, 2026): not the 2018 diesel Vectio Cs
# (#9061-9094), and the city gives them a type of their own (idMarki 5909, fewer seats). It listed
# 15 on 2026-10-25, all at Estrady; phototrans has all 54 (checked #9001, #9012, #9026, #9050;
# issue #108). The depot of the other 39 is assumed from those 15.
# ReloBus's MAN Lion's City 18 mild hybrids (#9701-9754, 2026) replace its Urbino 18 CNGs from
# 1 Dec 2026, a type of its own in the city's list (idMarki 5958, "MAN 18C, Hybryda"). It listed
# 14 on 2026-12-01, all at Estrady, and 9 ran on line 105 that day; phototrans has all 54
# (ReloBus's operator page, "9701-9754 ... 54/54"). The depot of the other 40 is assumed.
# MZA's new diesel Solaris Urbino 18s (#63xx, 2026; 170 ordered): the city files them under a type
# of their own (idMarki 5957, "Spalinowy", 39 seats) and listed 26 on 2026-11-28, 25 at R-3
# Ostrobramska and 1 at R-4 Stalowa, where the first was delivered (issue #132). One number places
# the type, and the rest follow with the city's depots. #6306 is also KMKM's Ikarus 260: both keep it.
# (make, model, number, operator, year, depot.)
EXTRA_BUSES = [
    ("Solaris", "Urbino 18", 6301, "MZA", 2026, 'R-3 "Ostrobramska" (R-10)'),
    *[("Otokar", "Kent C LF Mild Hybrid", n, "Mobilis", 2026, "Posag 7 Panien MOB") for n in range(9601, 9655)],
    *[("Yutong", "U12-B", n, "MZA", 2026, 'R-1 "Woronicza" (R-07)') for n in range(1940, 1970)],
    *[("Solaris", "Urbino 18E", n, "MZA", 2026, 'R-2 "Kleszczowa" (R-11)')
      for n in (5803, 5804, 5805, 5806, 5807, 5808, 5811, 5814, 5815, 5816, 5817, 5819, 5821,
                5822, 5823, 5827, 5828, 5829, 5830, 5831, 5833, 5835)],
    *[("Solaris", "Urbino 12E", n, "MZA", 2026, 'R-4 "Stalowa" (R-13)')
      for n in range(1700, 1729)],
    *[("Otokar", "Vectio C Mild Hybrid", n, "ReloBus", 2026, "Estrady RLB") for n in range(9001, 9055)],
    *[("MAN", "Lion's City 18 Hybrid", n, "ReloBus", 2026, "Estrady RLB") for n in range(9701, 9755)],
]
# Buses on loan for a trial, not (yet) in the ZTM database. The app tags them ON TEST:
# catchable and in the book, but, like vintage stock, outside the fleet % and the set
# badges, since they're gone again after a few weeks. (make, model, number, operator,
# depot, where it runs, when: shown where a build year would be, since a demo bus's
# year isn't what matters. Then the same two in Polish, for the app's Polish UI.)
# Never remove a row once its trial ends: people who caught the bus keep it in their
# book, and the book only shows models fleet.json still has.
# Irizar ie tram 12 #959: MZA's trial from R-4 Stalowa, mid to end of September 2026 (TransInfo, Polskie Radio 24), seen live on line 106 on
# 2026-09-25 (api.um.warszawa.pl). MZA's press office (email, 2026-10-02): extended to 23 October, mainly
# on 106 until 7 October (122 on 3 Oct, 166 on 4 Oct). Trial over on 23 Oct (2026-11-07: still showed as running).
# Solaris Urbino 10,5 electric #960 and Irizar ie bus 12 electric #956: ZTM's press release
# "Testujemy elektryczne autobusy" (ztm.waw.pl, Informacje prasowe, 16 Nov 2026). Both from MZA's
# R-1 Woronicza from 16 November for about 3-4 weeks, #960 mainly on 107, #956 mainly on 118 and
# 171. #956 is the same Irizar MZA tried from R-2 Kleszczowa in autumn 2024 (line 178, among
# others). Both seen live on 2026-11-16 (#960 on 107, #956 on 251, then 519; issue #120). #956 never
# kept to ZTM's 118 and 171, so its row names no line. The user last saw both in the city's data in
# early December; no source gives the day either trial ended, so their rows say only the month.
TEST_BUSES = [
    ("Irizar", "ie tram 12", 959, "MZA", 'R-4 "Stalowa" (R-13)',
     "TRIAL ENDED 23 OCT 2026 · NO LONGER RUNNING", "TRIAL ENDED OCT 2026",
     "TESTY ZAKOŃCZONE 23 PAŹ 2026 · JUŻ NIE JEŹDZI",
     "TESTY ZAKOŃCZONE PAŹ 2026"),
    ("Solaris", "Urbino 10.5 electric", 960, "MZA", 'R-1 "Woronicza" (R-07)',
     "TRIAL ENDED DEC 2026 · NO LONGER RUNNING", "TRIAL ENDED DEC 2026",
     "TESTY ZAKOŃCZONE GRU 2026 · JUŻ NIE JEŹDZI",
     "TESTY ZAKOŃCZONE GRU 2026"),
    ("Irizar", "ie bus 12", 956, "MZA", 'R-1 "Woronicza" (R-07)',
     "TRIAL ENDED DEC 2026 · NO LONGER RUNNING", "TRIAL ENDED DEC 2026",
     "TESTY ZAKOŃCZONE GRU 2026 · JUŻ NIE JEŹDZI",
     "TESTY ZAKOŃCZONE GRU 2026"),
]
TRIALS = {(make, model): t for make, model, _, _, _, *t in TEST_BUSES}
# Trials that are over, by (make, model): the day each ended, or just the month when no source
# gives the day. The row stays (see above), but the app and the API say it's no longer running.
# Add the day here when MZA's trial ends.
TRIAL_ENDED = {("Irizar", "ie tram 12"): "2026-10-23",
               ("Solaris", "Urbino 10.5 electric"): "2026-12",
               ("Irizar", "ie bus 12"): "2026-12"}

RETIRED = {
    ("BUS", "MAN", "A37", "Mobilis"): set(range(9501, 9562)),
    # Old trams ZTM still lists that neither KMKM's heritage list nor Warszawikia has: works cars,
    # or (#504) sold to a private buyer (issue #33, 2026-10-03).
    # #2400 too: KMKM keeps it, but with no seats, and tramwar.pl/twgosp.html lists it as a
    # transport works car rebuilt from #408 in 1969 (issue #33, 2026-10-05). It's in WORKS_TRAMS.
    ("TRAM", "Gdańska Fabryka Wagonów / WIwK", "K", "Tramwaje Warszawskie"): {2400, 2405},
    ("TRAM", "Konstal", "N", "Tramwaje Warszawskie"): {775, 1724, 1727, 1770},
    ("TRAM", "Konstal", "13N", "Tramwaje Warszawskie"): {504, 534, 535},
    # Struck off on 12.09.2025, a week after its partner #1316, and a works car at R-5 since
    # (tramwar.pl zmtab25.html, twgosp.html). The city still lists it (issue #33, 2026-10-05). It's in
    # WORKS_TRAMS.
    ("TRAM", "Konstal", "105N", "Tramwaje Warszawskie"): {1315},
    # Heritage cars waiting for repair, so not on the street (issue #33, 2026-10-04). Put them
    # back once they run again, and "tram-cred-d-wag-4egtw" back in VINTAGE.
    ("TRAM", "Credé/Düwag", "4EGTw", "Tramwaje Warszawskie"): {205},
    ("TRAM", "Konstal", "102N", "Tramwaje Warszawskie"): {42},
}

# Scrape rows the city's list has dropped that still exist. Anything else the city drops is
# gone: the 2008 Urbino 12s and 18s (#18xx, #88xx) left MZA in 2026, many sold on to other
# towns (phototrans.eu, checked 2026-10-05). (kind, number).
STILL_RUNNING = {
    # The 13N KMKM keeps for special runs, formally TW's works car (kmkm.waw.pl/tramwaje-lista,
    # tramwar.pl/twgosp.html).
    ("TRAM", "407"),
    # Runs as 1390+1386 (tramwar.pl/tram105n2k.html, 2026-09-16); the city dropped only 1390.
    ("TRAM", "1390"),
    # Still with their owners and no withdrawal on phototrans.eu (2026-10-05): off the road for
    # now, not gone. Recheck if they stay off the city's list. (2026-11-11: #7308, #9823 and
    # #9854 are back on the city's list, and so was #7322 — its return turned the SM18's 2015
    # batch all-LNG and broke a test. The entries stay: they only matter when the city drops
    # these again, and a city row wins meanwhile.)
    ("BUS", "6212"), ("BUS", "7308"), ("BUS", "7322"), ("BUS", "7717"),
    ("BUS", "9802"), ("BUS", "9823"), ("BUS", "9854"),
    # PKS Grodzisk's Urbino 12: on line 170 with its batch every day, though the city's list
    # dropped it (live feed, 2026-10-15).
    ("BUS", "9331"),
}


def batched(vs):
    """A model's vehicle rows as batches: one operator's vehicles of one year at one depot."""
    # A batch is one operator's vehicles of one year: KMKM's 1993 Ikarus 260 isn't part of
    # MZA's (#36), and the "Every operator" badge credits the operator of the vehicle caught.
    # And one depot's: a year's delivery is often split across depots (the 128Ns of 2014
    # run from R-1, R-3 and R-5), and the depot badges go by the batch.
    by_year = defaultdict(list)
    for v in vs:
        # Coded cars in batches of their own, so they can go under "codedWorksModels".
        by_year[(v["year"], short_carrier(v["carrier"]), parse_depot(v["depot"]), is_coded(int(v["number"])))].append(v)
    return [{"year": y, "depotCode": depot[0], "depotName": depot[1], "operator": carrier,
             "numbers": sorted(int(v["number"]) for v in bvs)}
            for (y, carrier, depot, _), bvs in sorted(by_year.items(), key=lambda kv: (kv[0][0] is None, -(kv[0][0] or 0), -len(kv[1])))]


def retired_numbers(m):
    return {n for b in m.get("retiredBatches", []) for n in b["numbers"]}


def split_retired(models):
    """A model with nothing left in service goes under "retiredModels", which only apps that
    know retired vehicles read: older ones see it gone, as they always did (keeping it would have
    handed 1.5 an uncatchable model). -> (models, retired models)"""
    live = [m for m in models if m["batches"]]
    gone = sorted((m for m in models if not m["batches"]), key=lambda m: (m["kind"], m["name"]))
    return live, gone


def with_vintage_extras(vehicles):
    """ZTM rows plus the preserved buses it doesn't list; marks split-out vintage rows."""
    out = []
    # A city row wins over a hand-added one, but not with a blank depot (#5830): that alone
    # would split the bus off into a batch of its own.
    extra_depot = {str(n): depot for _, _, n, _, _, depot in EXTRA_BUSES}
    for v in vehicles:
        if v["kind"] == "BUS" and not v["depot"] and v["number"] in extra_depot:
            v = {**v, "depot": extra_depot[v["number"]]}
        carrier = short_carrier(v["carrier"])
        if v["number"].isdigit() and int(v["number"]) in RETIRED.get((v["kind"], v["make"], v["model"], carrier), set()):
            continue
        make, model = MERGE.get((v["kind"], v["make"], v["model"]), (v["make"], v["model"]))
        v = {**v, "make": make, "model": model}
        if retype := RETYPE.get((v["kind"], v["number"])):
            v = {**v, "make": retype[0], "model": retype[1], "formerly": [slug(f"{v['kind']}-{make}-{model}")]}
            make, model = retype
        for numbers, part, part_id, *part_make in SPLIT.get((v["kind"], make, model), []):
            if v["number"].isdigit() and int(v["number"]) in numbers:
                # After a RETYPE, both old ids: 1363 was a 105Na, then a 105N2k.
                v = {**v, "make": part_make[0] if part_make else make, "model": part, "id": part_id,
                     "formerly": [*v.get("formerly", []), slug(f"{v['kind']}-{make}-{model}")]}
        split = VINTAGE_NUMBERS.get((v["kind"], v["make"], v["model"]), set())
        out.append({**v, "vintage": v["number"].isdigit() and int(v["number"]) in split})
    # Once ZTM catches up and lists one of these itself, its own row wins. A retired row doesn't:
    # Mobilis's Kent C #9650 left the city's list but is hand-added, and runs.
    listed = {(v["kind"], v["number"]) for v in vehicles if not v.get("retired")}
    for make, model, number, owner, year, depot in EXTRA_BUSES:
        if ("BUS", str(number)) in listed:
            continue
        out.append({"ztmId": "", "number": str(number), "make": make, "model": model,
                    "carrier": owner, "depot": depot, "kind": "BUS", "year": year, "vintage": False})
    for make, model, number, owner, depot, *_ in TEST_BUSES:
        if ("BUS", str(number)) in listed:
            continue
        out.append({"ztmId": "", "number": str(number), "make": make, "model": model,
                    "carrier": owner, "depot": depot, "kind": "BUS", "year": None,
                    "vintage": False, "onTest": True})
    # Neither of ZTM's lists has these, so a city row with one of their numbers is another
    # vehicle (#1983 is also MZA's 2024 Yutong U12): "unlisted" keeps its specs off them.
    for make, model, number, owner, year in EXTRA_VINTAGE_BUSES:
        out.append({"ztmId": "", "number": str(number), "make": make, "model": model,
                    "carrier": owner, "depot": "", "kind": "BUS", "year": year, "vintage": True,
                    "unlisted": True})
    # The same for the guest trams: a city row with one of their numbers would be another tram.
    for make, model, number, owner, year, *_ in GUEST_TRAMS:
        out.append({"ztmId": "", "number": str(number), "make": make, "model": model,
                    "carrier": owner, "depot": "", "kind": "TRAM", "year": year, "vintage": True,
                    "unlisted": True, **({"id": GUEST_IDS[(make, model)]} if (make, model) in GUEST_IDS else {})})
    # Filed as make "" and the type's display name as the model, so the model's code is the type;
    # the builder rides along for the model's make.
    for make, model, number, year, depot, job in WORKS_TRAMS:
        out.append({"ztmId": "", "number": str(number), "make": "", "builder": make,
                    "model": display_name(make, model),
                    "carrier": "Tramwaje Warszawskie", "depot": depot, "kind": "TRAM", "year": year,
                    "vintage": False, "works": job, "unlisted": True})
    for make, model, code, year, depot, job in CODED_WORKS:
        out.append({"ztmId": "", "number": str(coded_number(code)), "make": "", "builder": make,
                    "model": display_name(make, model),
                    "carrier": "Tramwaje Warszawskie", "depot": depot, "kind": "TRAM", "year": year,
                    "vintage": False, "works": job, "unlisted": True})
    return out


def display_name(make, model):
    return DISPLAY_NAMES.get((make, model), f"{make} {model}".strip())


def short_carrier(name):
    name = re.sub(r"\s*Sp\. z o\.o\.?$", "", name).strip()
    return CARRIERS.get(name, name)


def parse_depot(s):
    """'R-4 "Stalowa" (R-13)' -> ('R-4', 'Stalowa'); 'Kabaty' -> ('', 'Kabaty'). TW's works units
    are T-: 'T-1 "ZETiT"' -> ('T-1', 'ZETiT')."""
    m = re.match(r'([RT]-\d+)\s*"([^"]+)"', s)
    return (m.group(1), m.group(2)) if m else ("", s)


def slug(s):
    s = s.lower().translate(str.maketrans("ąćęłńóśźż", "acelnoszz"))
    return re.sub(r"[^a-z0-9]+", "-", s).strip("-")



def laid_out(value, depth=0):
    """JSON a diff can be read in: on one line, every nightly change was a 148 KB line.
    Keys one per line, a space of indent per level; a list of words on one line; fleet numbers
    in rows that break at each ten, so a bus leaving changes one short row and nothing after
    it moves. Parsers don't care, so every build, the Worker and the site read it as before.
    """
    pad, inner = " " * depth, " " * (depth + 1)
    plain = lambda v: json.dumps(v, ensure_ascii=False)
    if isinstance(value, dict) and value:
        rows = [f"{inner}{plain(k)}: {laid_out(v, depth + 1)}" for k, v in value.items()]
        text = "{\n" + ",\n".join(rows) + f"\n{pad}}}"
    elif isinstance(value, list) and value and all(type(v) is int for v in value):
        rows = [[value[0]]]
        for n in value[1:]:
            if n // 10 == rows[-1][-1] // 10:
                rows[-1].append(n)
            else:
                rows.append([n])
        text = (plain(value) if len(rows) == 1
                else "[\n" + ",\n".join(inner + ", ".join(map(str, row)) for row in rows) + f"\n{pad}]")
    elif isinstance(value, list) and any(isinstance(v, (dict, list)) for v in value):
        text = "[\n" + ",\n".join(inner + laid_out(v, depth + 1) for v in value) + f"\n{pad}]"
    else:
        text = plain(value)
    if depth == 0:
        assert json.loads(text) == value, "the laid-out fleet.json doesn't parse back to what was built"
    return text


def build(vehicles, city=None):
    city_rows = {(c["kind"], c["number"]): c for c in city["vehicles"]} if city else {}
    types = {(kind, t["idMarki"]): t for kind, ts in city["types"].items() for t in ts} if city else {}
    groups = defaultdict(list)
    for v in with_vintage_extras(vehicles):
        if not v["number"].isdigit():
            continue  # a suffixed number RENUMBER doesn't know yet
        split = v["vintage"] and (v["kind"], v["make"], v["model"]) in VINTAGE_NUMBERS
        groups[(v["kind"], v["make"], v["model"], split, v.get("works"))].append(v)
    # A retired row the hand-kept lists also have in service (EXTRA_BUSES) is that vehicle running.
    for key, vs in groups.items():
        running = {v["number"] for v in vs if not v.get("retired")}
        groups[key] = [v for v in vs if not (v.get("retired") and v["number"] in running)]
    # A retired row brings its own type and paint: the city's list may have given the number to
    # another vehicle since.
    def city_row(v):
        if v.get("retired"):
            return v if v.get("idMarki") else None
        return None if v.get("unlisted") else city_rows.get((v["kind"], v["number"]))

    models = []
    for (kind, make, model, split, works), vs in groups.items():
        if len({v["number"] for v in vs}) != len(vs):
            raise ValueError(f"duplicate fleet number in {make} {model}")
        # Retired vehicles get batches of their own, under "retiredBatches": apps that don't know
        # them see the model as if they'd simply gone (`split_retired`).
        live = [v for v in vs if not v.get("retired")]
        batches, retired_batches = batched(live), batched([v for v in vs if v.get("retired")])
        shown = live or vs
        years = [v["year"] for v in shown if v["year"]]
        model_id = (slug(f"tram-works-{works}-{model}") if works else
                    vs[0].get("id") or slug(f"{kind}-{make}-{model}") + ("-vintage" if split else ""))
        if len({v.get("id") for v in vs}) != 1:
            raise ValueError(f"{make} {model}: some numbers aren't in any SPLIT part")
        formerly = sorted({f for v in vs for f in v.get("formerly", [])} - {model_id})
        # Specs from the type most of this model's vehicles are, in the city's list.
        in_city = [c for v in vs if (c := city_row(v))]
        majority = Counter(c["idMarki"] for c in in_city).most_common(1)
        model_specs = specs(types[(kind, majority[0][0])], kind) if majority and (kind, majority[0][0]) in types else None
        # Vehicles of another type with other specs: the 2010 Lion's City Gs are diesel, the
        # 2019-20 ones CNG. Not by batch, since one year's delivery can mix types (Ursus CS2, 2017).
        odd = defaultdict(list)
        for c in in_city if model_specs else []:
            s = specs(types[(kind, c["idMarki"])], kind) if (kind, c["idMarki"]) in types else None
            if s and s != model_specs:
                odd[json.dumps(s, sort_keys=True)].append(int(c["number"]))
        variants = sorted(({"specs": json.loads(s), "numbers": sorted(ns)} for s, ns in odd.items()),
                          key=lambda v: v["numbers"][0])
        vintage = model_id in VINTAGE or split or all(v["vintage"] for v in vs)
        old_paint_ok = kind == "BUS" and not vintage
        liveries = {c["number"]: CITY_PAINTS[c.get("colour")] for c in in_city
                    if c.get("colour") in CITY_PAINTS and (CITY_PAINTS[c["colour"]] != "oldYellowRed" or old_paint_ok)}
        liveries |= {v["number"]: LIVERIES[(kind, int(v["number"]))] for v in vs if (kind, int(v["number"])) in LIVERIES}
        liveries = {n: l for n, l in liveries.items() if l}
        notes = {v["number"]: NOTES[(kind, int(v["number"]))]
                 | ({"coversRemark": True} if (kind, int(v["number"])) in COVERS_REMARK else {}) for v in vs
                 if str(v["number"]).isdigit() and (kind, int(v["number"])) in NOTES
                 and not ((vintage or works) and (kind, int(v["number"])) in BATCH_NOTED)}
        notes |= {v["number"]: YEAR_NOTES[(model_id, v["year"])] for v in vs
                  if (model_id, v["year"]) in YEAR_NOTES and v["number"] not in notes}
        if vintage:
            notes |= {v["number"]: VINTAGE_NOTES[(kind, int(v["number"]))] for v in vs
                      if str(v["number"]).isdigit() and (kind, int(v["number"])) in VINTAGE_NOTES}
        guests = {v["number"]: guest(int(v["number"])) for v in vs
                  if kind == "TRAM" and int(v["number"]) in GUESTS}
        generations = defaultdict(list)
        if kind == "BUS" and make == "Solaris":
            for v in vs:
                if (g := solaris_generation(int(v["number"]), v["year"])) is not None:
                    generations[str(g)].append(int(v["number"]))
        models.append({
            "id": model_id,
            "name": f"{model} {WORKS_JOBS[works][0]}" if works else display_name(make, model),
            # The type's name is English ("Gdańsk type K"); in Polish it's "typ K".
            **({"namePl": f"{model.replace(' type ', ' typ ')} {WORKS_JOBS[works][1]}"} if works else {}),
            "make": vs[0]["builder"] if works else make,
            "code": f"{make} {model}".strip(),
            "kind": kind,
            "operators": [c for c, _ in Counter(short_carrier(v["carrier"]) for v in shown).most_common()],
            "fleet": len(live),
            "firstYear": min(years) if years else None,
            "lastYear": max(years) if years else None,
            "batches": batches,
            # Curated models, split-out sets, and models that exist only as preserved buses.
            "vintage": vintage,
            "onTest": all(v.get("onTest", False) for v in vs),
            **({"works": True} if works else {}),
            **(dict(zip(("runs", "trial", "runsPl", "trialPl"), TRIALS[(make, model)]))
               if (make, model) in TRIALS else {}),
            **({"trialEnded": TRIAL_ENDED[(make, model)]} if (make, model) in TRIAL_ENDED else {}),
            **({"specs": model_specs} if model_specs else {}),
            **({"variants": variants} if variants else {}),
            **({"liveries": dict(sorted(liveries.items(), key=lambda kv: int(kv[0])))} if liveries else {}),
            **({"generations": {g: sorted(ns) for g, ns in sorted(generations.items())}} if generations else {}),
            **({"notes": dict(sorted(notes.items(), key=lambda kv: int(kv[0])))} if notes else {}),
            # Heritage cars lent by other cities (GUEST_TRAMS). Older apps ignore it.
            **({"guests": dict(sorted(guests.items(), key=lambda kv: int(kv[0])))} if guests else {}),
            # Ids this model's numbers were filed under before a SPLIT. Older apps ignore it.
            **({"formerly": formerly} if formerly else {}),
            # Split off into "retiredBatches" at the end (`split_retired`).
            **({"retiredBatches": retired_batches} if retired_batches else {}),
        })
    ids = Counter(m["id"] for m in models)
    noted = {(m["kind"], int(n)) for m in models for n in m.get("notes", {})}
    if lost := sorted(NOTES.keys() - noted):
        print(f"  notes for vehicles not in the book: {lost} (NOTES)")
    lost = {str(n) for n in GUESTS} - {n for m in models for n in m.get("guests", {})}
    assert not lost, f"GUEST_TRAMS not in the book: {sorted(lost)}"
    assert all(c == 1 for c in ids.values()), f"duplicate model ids: {[i for i, c in ids.items() if c > 1]}"
    for m in models:
        if m["kind"] != "BUS":
            continue
        nums = {n for b in m["batches"] for n in b["numbers"]}
        if m["make"] != "Solaris":
            stray = sorted(nums & GENERATION.keys() - SHARED_WITH_SOLARIS)
            assert not stray, f"{m['name']} has Solaris generations: {stray}"
        elif missing := sorted(nums - {n for ns in m.get("generations", {}).values() for n in ns}):
            print(f"  {m['name']}: no Solaris generation for {missing} (SOLARIS_GENERATIONS)")
    numbers = {m["id"]: {n for b in m["batches"] for n in b["numbers"]} for m in models}
    for m in models:
        # Trams only: 1000 and 1001 are bus numbers too.
        sets = [list(s) for s in FIXED_SETS if m["kind"] == "TRAM" and set(s) <= numbers[m["id"]]]
        if m["id"] in COUPLED:
            m["coupled"] = True
        if sets:
            m["sets"] = sets
        if m["kind"] == "TRAM" and (trailers := sorted(TRAILERS & numbers[m["id"]])):
            m["trailers"] = trailers
        if m["id"] in TOWING:
            m["tows"] = True
    for model_id, operator, until, about, about_pl, source in LEAVING:
        m = next((m for m in models if m["id"] == model_id), None)
        assert m, f"LEAVING: no model {model_id}"
        going = sorted(n for b in m["batches"] if b["operator"] == operator for n in b["numbers"])
        if going:
            m.setdefault("leaving", []).append({"until": until, "numbers": going, "operator": operator, "about": about,
                                                "aboutPl": about_pl, "source": source})
    # tramwar.pl's sets, on the coupled model that has every car of one. A set across models
    # (or with a car we don't have) is printed and left out. Emitted as "pairs", which older
    # app versions ignore.
    coupled = [m for m in models if m["id"] in COUPLED]
    for cars in json.loads(SETS.read_text())["sets"] if SETS.exists() else []:
        if m := next((m for m in coupled if set(cars) <= numbers[m["id"]]), None):
            m.setdefault("pairs", []).append(cars)
        elif any(set(cars) & numbers[m["id"]] for m in coupled):
            print(f"  - tramwar set {'+'.join(map(str, cars))} isn't within one model, left out")
    assert sum(len(m.get("trailers", [])) for m in models) == len(TRAILERS), "a TRAILERS number isn't in the data"
    assert not TOWING - numbers.keys(), f"TOWING ids not in the data any more: {TOWING - numbers.keys()}"
    missing = COUPLED - numbers.keys()
    assert not missing, f"COUPLED ids not in the data any more: {missing}"
    placed = sum(1 for m in models for _ in m.get("sets", []))
    assert placed == len(FIXED_SETS), "a FIXED_SETS pair isn't within one model"
    models.sort(key=lambda m: (m["kind"], -m["fleet"], m["name"]))
    missing = VINTAGE - {m["id"] for m in models}
    assert not missing, f"VINTAGE ids not in the data any more: {missing}"

    # In service only: a depot that has only retired vehicles left would be a new depot badge.
    depots = sorted({parse_depot(v["depot"]) + (v["kind"],) for v in vehicles if v["depot"] and not v.get("retired")})
    raw = json.loads(RAW.read_text())
    depots = [{"code": c, "name": n, "kind": k} for c, n, k in depots]
    previous = json.loads(OUT.read_text()) if OUT.exists() else None
    # Works cars apart: only apps that know them read "worksModels" (see WORKS_TRAMS).
    works = [m for m in models if m.get("works")]
    models, gone_models = split_retired([m for m in models if not m.get("works")])
    # And the coded ones apart from those (see CODED_WORKS): a model's coded batches go under
    # the same id, which the app adds to the plain model.
    coded = []
    for m in list(works):
        parts = [[b for b in m["batches"] if any(is_coded(n) for n in b["numbers"]) == c] for c in (False, True)]
        if not parts[1]:
            continue
        for part, into in zip(parts, (m, None)):
            years = [b["year"] for b in part if b["year"]]
            fields = {"batches": part, "fleet": sum(len(b["numbers"]) for b in part),
                      "firstYear": min(years) if years else None, "lastYear": max(years) if years else None}
            if into is None:
                coded.append({**m, **fields})
            elif part:
                into.update(fields)
            else:
                works.remove(m)
    # Sorted as `models` is, by the fleets that are left.
    works.sort(key=lambda m: (m["kind"], -m["fleet"], m["name"]))
    # Phones download fleet.json when this beats theirs (a plain string comparison), so it's
    # when the content last changed, to the minute: a second push on the same day still
    # reaches them. A rebuild that changes nothing keeps the old one, so it leaves no diff;
    # --touch stamps it anyway (for a file whose old stamp phones already have).
    dressed = wraps(models + works + coded)
    if (previous and previous["models"] == models and previous.get("worksModels", []) == works
            and previous.get("retiredModels", []) == gone_models
            and previous.get("codedWorksModels", []) == coded and previous.get("wraps", []) == dressed
            and previous["depots"] == depots and "--touch" not in sys.argv):
        fetched = previous["fetched"]
    else:
        fetched = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    city_en = f" and the city's open data (fetched {city['fetched']})" if city else ""
    city_pl = f" i otwarte dane miasta (stan z {city['fetched']})" if city else ""
    # Phones show only the models fleet.json has, so a vanished id hides people's catches.
    if previous and "--allow-drop" not in sys.argv:
        sections = ("models", "worksModels", "codedWorksModels", "retiredModels")
        gone = ({m["id"] for s in sections for m in previous.get(s, [])}
                - {m["id"] for m in models + works + coded + gone_models})
        if gone:
            print(f"refusing to write: model ids would disappear: {', '.join(sorted(gone))}\n"
                  "(rerun with --allow-drop if that's on purpose)", file=sys.stderr)
            sys.exit(1)
    OUT.write_text(laid_out({
        # ZTM is the base; the hand-kept lists above fill its gaps (new deliveries, trial
        # and club buses, names, build years).
        "source": f"Warsaw ZTM vehicle database (fetched {raw['fetched']}){city_en}, plus Warszawikia, "
                  "the KMKM club, tramwar.pl, TransInfo, phototrans.eu and live GPS",
        "sourcePl": f"Baza pojazdów ZTM Warszawa (stan z {raw['fetched']}){city_pl}, a także Warszawikia, "
                    "klub KMKM, tramwar.pl, TransInfo, phototrans.eu i GPS na żywo",
        "fetched": fetched,
        "models": models,
        "worksModels": works,
        "codedWorksModels": coded,
        "retiredModels": gone_models,
        "wraps": dressed,
        "depots": depots,
    }) + "\n")
    total = sum(m["fleet"] for m in models)
    gone = sum(len(b["numbers"]) for m in models + gone_models for b in m.get("retiredBatches", []))
    print(f"wrote {OUT.relative_to(ROOT)}: {len(models)} models, {total} vehicles in service, {gone} retired, {len(depots)} depots"
          f" (+ {len(works)} works models, {sum(m['fleet'] for m in works)} cars,"
          f" {sum(m['fleet'] for m in coded)} with codes; {len(dressed)} wraps)")


if __name__ == "__main__":
    if "--scrape" in sys.argv:
        scrape()
    if "--tramwar" in sys.argv:
        fetch_sets()
    if "--offline" not in sys.argv:
        before = source_rows() if CITY.exists() else None
        old_city = load_city() if CITY.exists() else None
        fetch_city()
        if before is not None:
            update_ledger(before, with_city(load_raw(), load_city(), report=False), old_city,
                          date.today().isoformat())
    city = load_city()
    rows = with_city(load_raw(), city)
    build(rows + retired_rows(rows), city)

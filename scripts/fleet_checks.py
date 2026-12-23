#!/usr/bin/env python3
"""Things in fleet.json worth a second look, for the issue "Do sprawdzenia". Hints only: nothing
here changes the data, and a row closed by hand stays dismissed (--skip).

- Not on the feed for three weeks: the city's list drops a vehicle months after it leaves, but
  the tabor-live Worker notes the last day each vehicle ran (GET /v1/bots), so a batch going
  quiet shows long before. A whole batch quiet is a LEAVING candidate. Only batches with a real
  share quiet (QUIET_MIN, QUIET_SHARE): one or two missing are usually just in for repairs.
  Driver-training trams (TRAINING) don't count.
  Shown once the Worker has three weeks of days.
- czynaczas.pl (hints, credited, one vehicle a row as his terms allow) against our book: a
  vehicle whose model isn't what he gives the rest of its model, a different year, and a coupled
  set he lists that our usual sets (tramwar.pl) don't have.
- Solaris buses with no generation yet (SOLARIS_GENERATIONS).

Usage:  fleet_checks.py <body.md> --czynaczas <hints.json> --bots <bots.json> [--skip <file>]
Writes body.md only when there's something to show.
"""
import argparse
import json
import sys
from collections import Counter, defaultdict
from datetime import date, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
QUIET = timedelta(days=21)
QUIET_MIN, QUIET_SHARE = 3, 0.25
CODE = {"BUS": "3", "TRAM": "0"}
# Driver-training trams ("nauka jazdy"): out on the streets, but on no line, so never on the feed.
# Each from transphoto.org (its car pages or dated photos) and Wawkom, checked 2026-12-23.
TRAINING = {("TRAM", n) for n in (1297, 1298, 1337, 1338, 1343, 1344, 1357, 1358, 1369, 1370)}


def ranges(ns):
    ns, out = sorted(ns), []
    for n in ns:
        if out and n == out[-1][1] + 1:
            out[-1][1] = n
        else:
            out.append([n, n])
    return ", ".join(f"{a}" if a == b else f"{a}–{b}" for a, b in out)


def quiet(fleet, bots, today):
    """Batches with vehicles the feed hasn't shown for QUIET, as (model, operator, year, quiet, all)."""
    since = bots.get("since")
    if not since or today - date.fromisoformat(since) < QUIET:
        return None
    seen = bots.get("seen", {})
    cut = (today - QUIET).isoformat()
    ran = lambda kind, n: seen.get(f"{kind}/{n}", "") >= cut
    out = []
    for m in fleet["models"]:
        if m.get("vintage") or m.get("onTest") or m.get("works"):
            continue
        # The feed has one row per coupled set, under either car: a car ran if its partner did.
        # The number next door only stands in for a partner we don't know.
        partner = {}
        for a, b in (m.get("pairs") or []) + (m.get("sets") or []):
            partner[a], partner[b] = b, a
        nums = {n for b in m["batches"] for n in b["numbers"]}
        trailers = set(m.get("trailers") or [])
        for b in m["batches"]:
            numbers = [n for n in b["numbers"] if (m["kind"], n) not in TRAINING]
            gone = [n for n in numbers if n not in trailers and not ran(m["kind"], n)
                    and not (n in partner and ran(m["kind"], partner[n]))
                    and not (m.get("coupled") and n not in partner and any(ran(m["kind"], x) for x in (n - 1, n + 1) if x in nums))]
            if len(gone) >= max(QUIET_MIN, QUIET_SHARE * len(numbers)):
                out.append((m["name"], b.get("operator") or "?", b["year"], gone, len(numbers)))
    return out


def words(name):
    """A model name's words, without what only says how fine the name is: the "Alstom" of
    Alstom Konstal, and sub-variants like the /1 and /3 of 116Na."""
    return {w for w in name.casefold().replace("/", " /").split() if w != "alstom" and not w.startswith("/")}


def same(a, b):
    """One name is the other, or a shorter form of it: "Urbino 12" and "Urbino 12 III W9",
    "Konstal 105N2k" and "Alstom Konstal 105N2k". Not "CitySmile CS12" and "CS12E" (diesel and
    electric), nor "105Ni" and "105N2k"."""
    a, b = words(a), words(b)
    return bool(a and b) and (a <= b or b <= a)


def hand_placed():
    """(kind, number) of vehicles fetch_fleet.py's hand-kept lists put in a model, from sources
    (tramwar.pl, Warszawikia) that outrank a hint."""
    sys.path.insert(0, str(ROOT / "scripts"))
    import fetch_fleet as f
    out = {("TRAM", n) for n in f.NI_105} | {(k, int(n)) for k, n in f.RETYPE}
    for (kind, *_), parts in f.SPLIT.items():
        out |= {(kind, n) for part in parts for n in part[0]}
    return out


def czynaczas_rows(fleet, cars):
    model, year, sets = [], [], []
    placed = hand_placed()
    ours = {}
    for m in fleet["models"]:
        for b in m["batches"]:
            for n in b["numbers"]:
                ours[(m["kind"], n)] = (m, b["year"])
    for m in fleet["models"]:
        his = {n: cars.get(f"{CODE[m['kind']]}/{n}") for b in m["batches"] for n in b["numbers"]}
        named = {n: " ".join(f"{c.get('brand') or ''} {c.get('model') or ''}".split()) for n, c in his.items() if c}
        top = Counter(x.casefold() for x in named.values()).most_common(1)
        # Only where he's clear about the model: a stray row stands out against the rest.
        if len(named) >= 5 and top and top[0][1] >= 0.8 * len(named):
            usual = next(x for x in named.values() if x.casefold() == top[0][0])
            # A finer name than ours is no mistake (our City Smile holds his CS12 and CS12E): only
            # his naming another model we have is, and never for a vehicle a source placed by hand.
            model += [(m["kind"], n, m["name"], name, usual) for n, name in sorted(named.items())
                      if not same(name, usual) and not same(name, m.get("code", ""))
                      and (m["kind"], n) not in placed
                      and any(o is not m and o["kind"] == m["kind"] and (same(name, o["name"]) or same(name, o.get("code", "")))
                              for o in fleet["models"])]
        if not (m.get("vintage") or m.get("works")):
            for b in m["batches"]:
                for n in b["numbers"]:
                    c = his.get(n)
                    # A year apart is built vs into service, not a mistake.
                    if c and c.get("year") and b.get("year") and abs(int(c["year"]) - b["year"]) > 1:
                        year.append((m["kind"], n, m["name"], b["year"], int(c["year"])))
        if m.get("coupled"):
            known = {frozenset(p) for p in (m.get("pairs") or []) + (m.get("sets") or [])}
            for n, c in sorted(his.items()):
                parts = c and c.get("set") and c["set"].split("+")
                if parts and len(parts) == 2 and all(p.isdigit() for p in parts):
                    pair = frozenset(int(p) for p in parts)
                    if n == min(pair) and len(pair) == 2 and pair not in known:
                        sets.append((n, c["set"], m["name"]))
    return model, year, sets


def no_generation(fleet):
    out = []
    for m in fleet["models"]:
        if m["make"] == "Solaris" and m["kind"] == "BUS" and not m.get("vintage") and "Urbino" in m["name"]:
            have = {n for ns in (m.get("generations") or {}).values() for n in ns}
            missing = [n for b in m["batches"] for n in b["numbers"] if n not in have]
            if missing:
                out.append((m["name"], missing))
    return out


def main():
    args = argparse.ArgumentParser()
    args.add_argument("body")
    args.add_argument("--czynaczas", type=Path)
    args.add_argument("--bots", type=Path)
    args.add_argument("--skip", type=Path)
    args = args.parse_args()
    fleet = json.loads((ROOT / "Tabor/Resources/fleet.json").read_text())
    load = lambda p: json.loads(p.read_text()) if p and p.exists() else {}
    cars, bots = load(args.czynaczas).get("vehicles", {}), load(args.bots)
    skip = set(args.skip.read_text().splitlines()) if args.skip and args.skip.exists() else set()
    today = date.today()
    sys.path.insert(0, str(ROOT / "scripts"))
    from phototrans import Phototrans
    photo = Phototrans(fleet)
    keep = lambda row: row.split(" | ")[0].lstrip("| ") + " | " + row.split(" | ")[1] not in skip

    out = []
    q = quiet(fleet, bots, today)
    if q:
        out += ["**Nie jeżdżą od 3 tygodni**", "",
                "| Model | Przewoźnik, rok | Ile | Numery |", "|---|---|---|---|"]
        for name, op, year, gone, total in sorted(q, key=lambda x: -len(x[3])):
            whole = "**cała partia**" if len(gone) == total else f"{len(gone)} z {total}"
            out.append(f"| {name} | {op}, {year} | {whole} | {ranges(gone)} |")
        out.append("")
    model, year, sets = czynaczas_rows(fleet, cars) if cars else ([], [], [])
    rows = [f"| {k} #{n} | inny model | u nas {ours}; w czynaczas.pl {his}, a reszta to {usual} | "
             f"{photo.link(k, n)} |" for k, n, ours, his, usual in model]
    rows += [f"| {k} #{n} | inny rok | {name}: u nas {a}, w czynaczas.pl {b} | {photo.link(k, n)} |"
             for k, n, name, a, b in year]
    rows += [f"| TRAM #{n} | inny skład | {name}: w czynaczas.pl {s}, nie ma go w naszych składach | "
             f"{photo.link('TRAM', n)} |" for n, s, name in sets]
    rows = [r for r in rows if keep(r)]
    if rows:
        out += ["**Inaczej niż w [czynaczas.pl](https://czynaczas.pl)**", "",
                "| Pojazd | Co | Szczegóły | Sprawdź |", "|---|---|---|---|"] + rows + [""]
    gens = no_generation(fleet)
    if gens:
        out += ["**Solarisy bez generacji**", ""] + [f"- {name}: {ranges(ns)}" for name, ns in gens] + [""]
    if not out:
        print("nothing to check")
        return
    out.append("<sub>[Nie wiesz, co to?](https://zlaptabor.app/boty#do-sprawdzenia)</sub>")
    text = "\n".join(out) + "\n"
    print(text)
    Path(args.body).write_text(text)


if __name__ == "__main__":
    main()

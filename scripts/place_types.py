#!/usr/bin/env python3
"""A pull request's worth of work for a bus type the city lists but no model has yet.

The nightly build leaves such a type out ("? BUS type 5958 fits no model yet") and lists it in
the issue "Pojazdy bez modelu". Placing it takes one line in EXTRA_BUSES: one of its numbers
under a make and model, and the rest of the type follows with the city's depots (#6301 placed
MZA's 2026 Urbino 18s). This writes that line from the city's own make and model, so the PR
needs only a human's name for it (which sets the model id for good) and any numbers phototrans
confirms that the city doesn't list yet.

Usage:  place_types.py waiting <build.txt>      # the bus types the build left out, one a line
        place_types.py add <idMarki> <body.md>  # writes the line into fetch_fleet.py, and the PR text

Trams stay issue-only: a new tram type is rare, and TW's types want tramwar.pl's names.
"""
import json
import re
import sys
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts/fetch_fleet.py"
sys.path.insert(0, str(ROOT / "scripts"))
import fetch_fleet  # noqa: E402  (for short_carrier; its build runs only as __main__)


def waiting(build):
    for line in Path(build).read_text().splitlines():
        if m := re.match(r"\? BUS type (\d+) fits no model yet", line.strip()):
            print(m.group(1))


def q(s):
    """A string as fetch_fleet.py writes it: double quotes, single when it holds some."""
    return f"'{s}'" if '"' in s else f'"{s}"'


def add(id_marki, body):
    city = json.loads((ROOT / "data/ztm-pojazdy.json").read_text())
    kind = next((t for t in city["types"]["BUS"] if t["idMarki"] == id_marki), None)
    if not kind:
        # main hasn't got tonight's list (its push lost a race): tomorrow's run tries again.
        print(f"type {id_marki} isn't in data/ztm-pojazdy.json", file=sys.stderr)
        sys.exit(3)
    cars = sorted((v for v in city["vehicles"] if v["kind"] == "BUS" and v["idMarki"] == id_marki),
                  key=lambda v: int(v["number"]) if v["number"].isdigit() else 10**9)
    first = cars[0]
    make, model = kind["marka"].strip(), kind["typ"].strip()
    operator = fetch_fleet.short_carrier(first["carrier"])
    numbers = [v["number"] for v in cars]
    line = f"    ({q(make)}, {q(model)}, {int(first['number'])}, {q(operator)}, {first['year']}, {q(first['depot'])}),\n"
    note = (f"    # Placed by the fleet bot from the city's list ({date.today()}): its type {id_marki}, "
            f"\"{make} {model}\", {len(cars)} so far.\n"
            f"    # TODO: name it (make and model set the model id for good) and say where it's from.\n")
    src = SCRIPT.read_text()
    start = src.index("\nEXTRA_BUSES = [\n")
    end = src.index("\n]\n", start)
    SCRIPT.write_text(src[:end + 1] + note + line + src[end + 1:])
    power = ", ".join(x for x in (kind.get("rodzajZasilania"), kind.get("zasilanie")) if x)
    Path(body).write_text(f"""The city's list has a bus type no model has yet: **{make} {model}** (type {id_marki}), \
{len(cars)} so far ({operator}, {first['year']}, {first['depot']}; {kind.get('dlugosc') or '?'} mm, {power or '?'}).

Numbers: {', '.join(numbers)}

This adds one of them to `EXTRA_BUSES` under the city's make and model, and the rest of the type \
follows. Before merging:

1. Give it a real make and model in `scripts/fetch_fleet.py` (the city's codes are rarely what \
spotters call it, and they become the model id for good) and, if the name needs it, a \
`DISPLAY_NAMES` entry.
2. Add numbers a source confirms that the city doesn't list yet.
3. Rebuild: `python3 scripts/fetch_fleet.py --offline`, then `python3 scripts/export_models_csv.py`, \
and commit both.

The tests run once you push to this branch (a PR the bot opens starts no workflows). Each night \
the bot rebuilds the branch from `main` until someone else commits to it; after that it's yours. \
Closing it unmerged leaves this type to the issue \"Pojazdy bez modelu\".
""")


if __name__ == "__main__":
    if sys.argv[1] == "waiting":
        waiting(sys.argv[2])
    else:
        add(int(sys.argv[2]), sys.argv[3])

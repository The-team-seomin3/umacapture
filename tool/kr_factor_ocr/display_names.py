"""Reproduce the KR display table from a module directory and normalized Scout DB."""
import argparse
import json
import re
import sqlite3
from collections import Counter, defaultdict
from contextlib import closing
from pathlib import Path


def display_names(module, master):
    entries = json.loads((module / "factor_info.json").read_bytes())
    labels = json.loads((module / "labels.json").read_bytes())
    if labels["race_strategy.name"] != ["逃げ", "先行", "差し", "追込"]:
        raise ValueError("Verify strategy slot meanings for this module")
    if sorted(e["sid"] for e in entries) != list(range(len(labels["factor.name"]))):
        raise ValueError("Factor labels and SIDs do not correspond")
    groups = defaultdict(set)
    representatives = {}
    with closing(sqlite3.connect(master.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        for fid, group, star, name in db.execute("SELECT factor_id, factor_group_id, stars, name_ko FROM factor"):
            groups[group].add(name)
            if star == 1:
                representatives[fid] = group
    mapped_groups = Counter(representatives.get(entry["gid"]) for entry in entries)
    names = {}
    for entry in entries:
        group = representatives.get(entry["gid"])
        if group is None or mapped_groups[group] != 1 or len(groups[group]) != 1:
            continue
        name = next(iter(groups[group]))
        if isinstance(name, str) and re.search("[가-힣]", name) and not re.search("[ぁ-ゖァ-ヺ]", name):
            names[entry["sid"]] = name
    return names


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("module", type=Path)
    parser.add_argument("master", type=Path)
    args = parser.parse_args()
    names = display_names(args.module, args.master)
    print("// Verified Capture SID to Korean display name. Source identities and coverage are in docs/kr-factor-app.md.")
    print("const koreanFactorNames = <int, String>{")
    for sid, name in sorted(names.items()):
        literal = json.dumps(name, ensure_ascii=False).replace("$", "\\$")
        print(f"  {sid}: {literal},")
    print("};")

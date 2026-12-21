"""Read the KR master skill icon classification for reviewed white factors."""
from __future__ import annotations

import argparse
from collections import defaultdict
from contextlib import closing
import hashlib
import json
from pathlib import Path
import sqlite3
import sys


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def catalog(master, master_sha256):
    path = master.resolve(strict=True)
    pin = master_sha256.lower()
    if digest(path) != pin:
        raise ValueError("KR master SHA-256 differs from its supplied pin")
    if any(Path(str(path) + suffix).exists() for suffix in ("-wal", "-journal")):
        raise ValueError("Supply a standalone pinned KR master")
    candidates = defaultdict(list)
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        # The icon rule and localized skill-name table are shared with
        # kr_green_skill_ocr/read_green_skills.py's green_catalog.
        for gid, icon, name in db.execute(
            'SELECT s.id,s.icon_id,t.text FROM skill_data s JOIN text_data t ON t."index"=s.id '
            'AND t.category=47'
        ):
            if type(gid) is int and gid > 0:
                candidates[gid].append((icon, name))
    known, green = [], []
    for gid, rows in sorted(candidates.items()):
        if len(rows) != 1:
            continue
        icon, name = rows[0]
        if type(icon) is not int or icon <= 0 or not isinstance(name, str) or not name.strip():
            continue
        known.append(gid)
        if 10000 <= icon <= 19999 or icon == 20181:
            green.append(gid)
    if not known:
        raise ValueError("No uniquely classified KR skill entries")
    if digest(path) != pin or any(Path(str(path) + suffix).exists() for suffix in ("-wal", "-journal")):
        raise ValueError("KR master changed during classification")
    return {"version": 1, "master_sha256": pin, "known": known, "green": green}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--master", required=True, type=Path)
    parser.add_argument("--master-sha256", required=True)
    args = parser.parse_args(argv)
    try:
        print(json.dumps(catalog(args.master, args.master_sha256), separators=(",", ":")))
    except (OSError, ValueError, sqlite3.Error) as exc:
        print(str(exc), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

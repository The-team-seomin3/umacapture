"""Generate verified KR display names from extracted Capture metadata and a KR Scout snapshot.

Run once per supported module; compare the resulting maps between revisions before
sharing them at runtime. A retained module without skill_info.json has no skill map.
"""
import argparse
import json
import re
import sqlite3
from collections import Counter, defaultdict
from contextlib import closing
from pathlib import Path


def usable_name(name, upstream):
    """Keep Korean text or an identical international spelling from both sources."""
    if not isinstance(name, str) or not name.strip() or re.search("[ぁ-ゖァ-ヺ]", name):
        return False
    if re.search("[가-힣]", name):
        return True
    return name == upstream and re.search("[A-Za-z]", name) is not None and not re.search("[㐀-鿿]", name)


def read_rows(module, filename, labels):
    rows = json.loads((module / filename).read_bytes())
    if sorted(row["sid"] for row in rows) != list(range(len(labels))):
        raise ValueError(f"{filename} SIDs do not match the label positions")
    return rows


def game_display_names(module, master):
    labels = json.loads((module / "labels.json").read_bytes())
    with closing(sqlite3.connect(master.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        if db.execute("SELECT DISTINCT source_region FROM master_snapshot").fetchall() != [("KR",)]:
            raise ValueError("Expected a normalized KR master")
        skills = dict(db.execute("SELECT skill_id, name_ko FROM skill"))
        characters = dict(db.execute("SELECT chara_id, name_ko FROM character"))
        cards = {
            card: (character, outfit)
            for card, character, outfit in db.execute(
                "SELECT c.card_id, c.chara_id, p.outfit_name_ko FROM character_card c "
                "LEFT JOIN card_profile p ON p.card_id = c.card_id"
            )
        }

    skill_names = {}
    if (module / "skill_info.json").is_file():
        skill_labels = labels["skill.name"]
        rows = read_rows(module, "skill_info.json", skill_labels)
        counts = Counter(row["gid"] for row in rows)
        for row in rows:
            sid, gid = row["sid"], row["gid"]
            name = skills.get(gid)
            if counts[gid] == 1 and usable_name(name, skill_labels[sid]):
                skill_names[sid] = name

    wearer_labels = labels["character.character"]
    wearer_rows = read_rows(module, "character_info.json", wearer_labels)
    wearer_sids = defaultdict(list)
    for row in wearer_rows:
        sid = row["sid"]
        if row["names"][0] != wearer_labels[sid]:
            raise ValueError(f"Character metadata conflicts with label at SID {sid}")
        wearer_sids[wearer_labels[sid]].append(sid)

    card_labels = labels["character.card"]
    card_rows = read_rows(module, "character_card_info.json", card_labels)
    gid_counts = Counter(row["gid"] for row in card_rows)
    char_ids = defaultdict(set)
    char_sids = defaultdict(set)
    matched_cards = []
    for row in card_rows:
        sid, gid = row["sid"], row["gid"]
        if gid not in cards or gid_counts[gid] != 1:
            continue
        # Greedy title preserves nested brackets in the formal outfit name.
        parsed = re.fullmatch(r"(\[.+\])(.+)", card_labels[sid])
        if not parsed:
            continue
        title, wearer = parsed.groups()
        if len(wearer_sids[wearer]) != 1:
            continue
        char_sid = wearer_sids[wearer][0]
        char_id, outfit = cards[gid]
        char_ids[char_sid].add(char_id)
        char_sids[char_id].add(char_sid)
        matched_cards.append((sid, char_sid, outfit, title))

    char_names = {}
    for sid, ids in char_ids.items():
        if len(ids) == 1:
            char_id = next(iter(ids))
            name = characters.get(char_id)
            if len(char_sids[char_id]) == 1 and usable_name(name, wearer_labels[sid]):
                char_names[sid] = name

    card_names = {}
    for sid, char_sid, outfit, upstream in matched_cards:
        if char_sid in char_names and usable_name(outfit, upstream):
            card_names[sid] = f"{outfit} {char_names[char_sid]}"
    return skill_names, char_names, card_names


def write_dart(tables):
    print("// Generated with tool/kr_factor_ocr/game_display_names.py; see docs/kr-factor-app.md.")
    for table, names in zip(("koreanSkillNames", "koreanCharacterNames", "koreanCardNames"), tables, strict=True):
        print(f"const {table} = <int, String>{{")
        for sid, text in sorted(names.items()):
            literal = json.dumps(text, ensure_ascii=False).replace("$", "\\$")
            print(f"  {sid}: {literal},")
        print("};")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("module", type=Path)
    parser.add_argument("master", type=Path)
    args = parser.parse_args()
    write_dart(game_display_names(args.module, args.master))

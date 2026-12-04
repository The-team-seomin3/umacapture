import json
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

from game_display_names import game_display_names


class GameDisplayNamesTest(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.module = Path(root.name)
        self.master = self.module / "snapshot.sqlite"
        with closing(sqlite3.connect(self.master)) as db:
            db.executescript("""
                CREATE TABLE master_snapshot (source_region TEXT);
                INSERT INTO master_snapshot VALUES ('KR');
                CREATE TABLE skill (skill_id INTEGER PRIMARY KEY, name_ko TEXT);
                INSERT INTO skill VALUES (99, '영감'), (100, 'Sky'), (101, '空'), (102, 'カナ');
                CREATE TABLE character (chara_id INTEGER PRIMARY KEY, name_ko TEXT);
                INSERT INTO character VALUES (44, '달'), (55, '해');
                CREATE TABLE character_card (card_id INTEGER PRIMARY KEY, chara_id INTEGER);
                INSERT INTO character_card VALUES (9000, 44), (8000, 44), (7000, 55);
                CREATE TABLE card_profile (card_id INTEGER PRIMARY KEY, outfit_name_ko TEXT);
                INSERT INTO card_profile VALUES (9000, '[달빛]'), (8000, '[Dawn [II]]'), (7000, '[해돋이]');
            """)
        self.labels = {
            "skill.name": ["心", "Sky", "空", "カナ", "No match"],
            "character.character": ["月", "太陽"],
            "character.card": ["[月光]月", "[Dawn [II]]月", "[朝日]太陽", "[No card]月"],
        }
        self.write("labels", self.labels)
        self.write("skill_info", [{"sid": i, "gid": gid} for i, gid in enumerate([99, 100, 101, 102, 103])])
        self.write("character_info", [{"sid": 0, "names": ["月"]}, {"sid": 1, "names": ["太陽"]}])
        self.write("character_card_info", [
            {"sid": 0, "gid": 9000}, {"sid": 1, "gid": 8000},
            {"sid": 2, "gid": 7000}, {"sid": 3, "gid": 1},
        ])

    def write(self, name, value):
        (self.module / f"{name}.json").write_text(json.dumps(value), encoding="utf-8")

    def test_sid_zero_formal_titles_and_filtered_or_missing_names(self):
        skills, characters, cards = game_display_names(self.module, self.master)
        self.assertEqual(skills, {0: "영감", 1: "Sky"})
        self.assertEqual(characters, {0: "달", 1: "해"})
        self.assertEqual(cards, {0: "[달빛] 달", 1: "[Dawn [II]] 달", 2: "[해돋이] 해"})

    def test_conflicting_wearer_or_duplicate_skill_gid_is_unresolved(self):
        self.labels["character.card"][2] = "[朝日]月"
        self.write("labels", self.labels)
        self.write("skill_info", [{"sid": i, "gid": gid} for i, gid in enumerate([99, 99, 101, 102, 103])])
        self.assertEqual(game_display_names(self.module, self.master), ({}, {}, {}))

    def test_partial_module_does_not_infer_skill_ids_from_label_positions(self):
        (self.module / "skill_info.json").unlink()
        skills, characters, cards = game_display_names(self.module, self.master)
        self.assertEqual(skills, {})
        self.assertEqual(len(characters), 2)
        self.assertEqual(len(cards), 3)

    def test_misaligned_sid_rejected(self):
        self.write("character_card_info", [{"sid": 1, "gid": 9000}])
        with self.assertRaisesRegex(ValueError, "SIDs"):
            game_display_names(self.module, self.master)

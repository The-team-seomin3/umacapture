from contextlib import closing
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

import cv2
import numpy as np

import read_green_skills as skills


class GreenReaderTests(unittest.TestCase):
    def setUp(self):
        self.image = np.full((769, 656, 3), 240, dtype=np.uint8)
        self.record = {"skills": [{"id": 0}]}
        self.anchor = {"h": "ScreenStart", "v": "ScreenStart"}
        self.row = {"model": "skill", "prediction": {"label": 0}, "rect": {
            "top_left": {"x": 68, "y": 554, "anchor": self.anchor},
            "bottom_right": {"x": 310, "y": 572, "anchor": self.anchor},
        }}
        self.predictions = {"skill_tab": [self.row]}

    def read(self):
        return skills.read_positions(self.record, self.predictions, self.image, {},
                                     lambda crops: [("", 0)] * len(crops))

    def test_category_and_absence_need_positive_evidence(self):
        self.image[550:576, 34:62] = (55, 238, 152)
        rows, complete = self.read()
        self.assertTrue(complete)
        self.assertEqual(rows[0], {"index": 0, "category": "green", "skill_id": None, "name": None,
                                   "name_evidence": {"readings": [], "suffix": None, "reason": "no_view"}})
        self.image[550:576, 34:62] = (32, 160, 255)
        rows, complete = self.read()
        self.assertEqual(rows[0]["category"], "non_green")
        self.assertEqual(rows[0]["name_evidence"], {"readings": [], "suffix": None, "reason": "not_green"})
        self.assertTrue(complete)
        self.image[550:576, 339:367] = (55, 238, 152)
        self.assertFalse(self.read()[1], "The unrecorded last slot contains an icon")
        self.image[:] = 240
        rows, complete = self.read()
        self.assertEqual(rows[0]["category"], "unknown")
        self.assertEqual(rows[0]["name_evidence"], {"readings": [], "suffix": None, "reason": "unknown_category"})
        self.assertFalse(complete)

    def test_green_position_keeps_each_observation_even_when_name_is_withheld(self):
        self.image[550:576, 34:62] = (55, 238, 152)
        self.image[558:566, 76:84] = 80
        catalog = {"예시○": {(13, "예시○")}, "다름": {(5, "다름"), (9, "다름")}, "가·나": {(2, "가・나")}}
        for first, second, reason in (
            (("가 · 나", .85), ("가・나", 1), "matched"),
            (("예시", .93), ("예시", .91), "unknown_tier"),
            (("예시○", .98), ("예시○", .99), "unknown_tier"),
            (("하나", .87), ("둘", .94), "disagreement"),
            (("하나", .87), ("하나", .84), "low_score"),
            (("  ", 0), ("하나", .9), "empty"),
            (("다름", .99), ("다름", .97), "ambiguous"),
            (("사례", .97), ("사례", .99), "unmatched"),
        ):
            with self.subTest(reason=reason):
                rows, coverage = skills.read_positions(self.record, self.predictions, self.image, catalog,
                                                       lambda _: [first, second])
                self.assertTrue(coverage)
                self.assertEqual(rows[0]["category"], "green")
                self.assertEqual((rows[0]["skill_id"], rows[0]["name"]),
                                 (2, "가・나") if reason == "matched" else (None, None))
                self.assertEqual(rows[0]["name_evidence"], {
                    "readings": [{"role": "original", "text": first[0], "score": first[1]},
                                 {"role": "padded", "text": second[0], "score": second[1]}],
                    "suffix": None, "reason": reason,
                })

    def test_skipped_positions_do_not_consume_the_next_green_pair(self):
        self.image[550:576, 34:62] = (32, 160, 255)
        self.image[550:576, 339:367] = (55, 238, 152)
        self.record["skills"].append({"id": 1})
        self.predictions["skill_tab"].append({"model": "skill", "prediction": {"label": 1}, "rect": {
            "top_left": {"x": 373, "y": 554, "anchor": self.anchor},
            "bottom_right": {"x": 615, "y": 572, "anchor": self.anchor},
        }})
        for radius in (5, 3):
            cv2.circle(self.image, (401, 562), radius, (80, 80, 80), 1)
        rows, coverage = skills.read_positions(self.record, self.predictions, self.image, {}, self.fail)
        self.assertTrue(coverage)
        self.assertEqual(rows[1]["name_evidence"], {"readings": [], "suffix": "◎", "reason": "no_view"})
        self.image[558:566, 377:385] = 80

        def recognize(crops):
            self.assertEqual(len(crops), 2)
            return [("예 시", .98), ("예시", .99)]

        rows, coverage = skills.read_positions(self.record, self.predictions, self.image,
                                               {"예시◎": {(17, "예시◎")}}, recognize)
        self.assertTrue(coverage)
        self.assertEqual(rows[0]["name_evidence"]["reason"], "not_green")
        self.assertEqual(rows[1], {"index": 1, "category": "green", "skill_id": 17, "name": "예시◎",
                                   "name_evidence": {"suffix": "◎", "reason": "matched", "readings": [
                                       {"role": "original", "text": "예 시", "score": .98},
                                       {"role": "padded", "text": "예시", "score": .99},
                                   ]}})

    def test_truncated_rows_and_wrong_native_binding(self):
        self.image[550:576, 34:62] = (32, 160, 255)
        self.image = self.image[:700]
        self.assertFalse(self.read()[1])
        self.row["prediction"]["label"] = True
        with self.assertRaisesRegex(ValueError, "disagree"):
            self.read()
        self.row["prediction"]["label"] = 0
        self.row["rect"]["bottom_right"]["x"] = 657
        with self.assertRaisesRegex(ValueError, "rectangle"):
            self.read()

    def test_positive_circle_tier_geometry(self):
        mask = np.zeros((18, 40), np.uint8)
        cv2.circle(mask, (25, 8), 5, 1, 1)
        self.assertEqual(skills.ring_suffix(mask > 0), ("○", 20))
        cv2.circle(mask, (25, 8), 3, 1, 1)
        self.assertEqual(skills.ring_suffix(mask > 0), ("◎", 20))
        # Ink at the shoulder of the outer ring can touch the old corner
        # margin, while its two diameter readings still resolve both rings.
        mask[3, 21] = 1
        self.assertEqual(skills.ring_suffix(mask > 0), ("◎", 20))
        mask[3, 20] = 1
        self.assertEqual(skills.ring_suffix(mask > 0)[0], "")
        mask[3:14, 20:31] = 1
        self.assertEqual(skills.ring_suffix(mask > 0)[0], "")

    def test_faint_double_ring_retry_requires_identical_glyph_boundaries(self):
        crop = np.full((18, 40, 3), 240, dtype=np.uint8)
        crop[5:11, 5:11] = 100
        for second, expected in ((("◎", 20), "◎"), (("◎", 21), ""), (("○", 20), ""), (("", 40), "")):
            with self.subTest(second=second):
                with patch.object(skills, "ring_suffix", side_effect=[("", 40), ("◎", 20), second]):
                    self.assertEqual(skills.name_views(crop)[0], expected)

    def test_lookup_preserves_circle_tiers_and_ambiguity(self):
        catalog = {"예시○": {(13, "예시○")}, "예시◎": {(17, "예시◎"), (19, "예시◎")}}
        pair = [("예 시", 0.98), ("예시", 0.99)]
        self.assertEqual(skills.lookup(pair, "○", catalog), (13, "예시○"))
        self.assertEqual(skills.lookup(pair, "◎", catalog), (None, None))
        self.assertEqual(skills.lookup(pair, "", catalog), (None, None))
        catalog["예시"] = {(11, "예시")}
        self.assertEqual(skills.lookup(pair, "", catalog), (None, None))
        self.assertEqual(skills.lookup([("예시", 0.9), ("예사", 0.9)], "○", catalog), (None, None))
        self.assertEqual(skills.lookup([("예시", 0.99), ("예시", 0.3)], "○", catalog), (None, None))

    def test_catalog_binds_game_skill_and_green_icon(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "master.mdb"
            with closing(sqlite3.connect(path)) as db, db:
                db.executescript("""
                    CREATE TABLE skill_data (id INTEGER, icon_id INTEGER);
                    CREATE TABLE text_data (category INTEGER, "index" INTEGER, text TEXT);
                    INSERT INTO skill_data VALUES (17, 10041), (18, 20011), (19, 10021), (210141, 20181);
                    INSERT INTO text_data VALUES (47, 17, '하나○'), (47, 18, '둘'), (48, 19, '설명'),
                        (47, 210141, '레이스의 진수・심');
                """)
            catalog = skills.green_catalog(path)
            self.assertEqual(set(catalog), {"하나○", "레이스의진수·심"})
            pair = [("레이스의 진수·심", 0.99), ("레이스의 진수·심", 0.94)]
            self.assertEqual(skills.lookup(pair, "", catalog), (210141, "레이스의 진수・심"))
            catalog["레이스의진수·심"].add((999, "레이스의 진수·심"))
            self.assertEqual(skills.lookup(pair, "", catalog), (None, None))

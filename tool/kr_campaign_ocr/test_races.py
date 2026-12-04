"""Exercise ambiguous KR race titles and independently observed grade/win evidence."""
from unittest import TestCase, mock

import numpy as np

from races import badge_grade, cherry_title_pixels, read_races


def prediction(model, y, bottom, label=None):
    return {"model": model, "rect": {"top_left": {"x": 106, "y": y},
                                      "bottom_right": {"x": 480, "y": bottom}},
            "prediction": {"label": label}}


class RaceTests(TestCase):
    def setUp(self):
        self.frame = np.full((200, 656, 3), 255, dtype=np.uint8)
        self.frame[35:60, 44:103] = (230, 133, 55)
        self.rows = [prediction("race_title", 36, 56), prediction("race_place", 73, 93),
                     prediction("race_position", 42, 134, 1)]
        self.entries = {8: (123, "같은 이름", "grade_g1", "도쿄"), 9: (126, "같은 이름", "grade_g1", "서울")}

    def read(self, course):
        with mock.patch("races.race_catalog", return_value=(self.entries, {"같은이름": {8, 9}})):
            batches = [[("같은이름", 1), ("GI", 1)], [(course, 1)]]
            return read_races(self.frame, self.rows, [], "", lambda crops: batches.pop(0))[0]

    def test_matching_venue_selects_one_title_without_changing_placing(self):
        row = self.read("서울 잔디 1800m")
        self.assertEqual((row["title_sid"], row["grade"], row["position"]), (9, "G1", 2))

    def test_unknown_venue_preserves_observed_grade_but_no_identity(self):
        row = self.read("기타 잔디")
        self.assertEqual((row["title_sid"], row["grade"], row["status"]), (None, "G1", "unresolved"))

    def test_unreadable_grade_does_not_become_g1(self):
        self.assertIsNone(badge_grade(np.zeros((20, 50, 3), dtype=np.uint8), "GI"))
        self.assertIsNone(badge_grade(self.frame[36:56, 45:99], ""))
        self.assertEqual(badge_grade(self.frame[36:56, 45:99], "OP"), "OP")

    def test_numeric_badge_conflicting_with_color_is_unresolved(self):
        blue = self.frame[36:56, 45:99]
        self.assertIsNone(badge_grade(blue, "G3"))
        self.assertIsNone(badge_grade(blue, "G13"))
        self.assertEqual(badge_grade(blue, "G1"), "G1")
        self.assertEqual(badge_grade(blue, "GIl"), "G1")

    def test_badge_recovery_requires_matching_color_and_catalog(self):
        for token, color, catalog, expected in (
            ("GⅢl", (85, 200, 75), "grade_g3", "G3"),
            ("Pre-OP", (0, 165, 255), "grade_other", "PRE-OP"),
            ("[OP", (0, 165, 255), "grade_other", "OP"),
        ):
            with self.subTest(token=token):
                crop = np.full((20, 50, 3), color, dtype=np.uint8)
                self.assertEqual(badge_grade(crop, token, catalog), expected)
                self.assertIsNone(badge_grade(crop, token))
                self.assertIsNone(badge_grade(crop, token, "grade_g1"))
                self.assertIsNone(badge_grade(self.frame[36:56, 45:99], token, catalog))

    def test_retry_requires_unique_exact_g3_and_preserves_first_reading(self):
        self.frame[35:60, 44:103] = (85, 200, 75)
        for tags, expected in ((["grade_g3"], 0), (["grade_g1"], None), (["grade_g3"] * 2, None)):
            with self.subTest(tags=tags):
                entries = {s: (s + 1, "경주", tag, None) for s, tag in enumerate(tags)}
                with mock.patch("races.race_catalog", return_value=(entries, {"경주": set(entries)})):
                    batches = [[("경쥬", 1), ("G3", 1)], [("경주", 1)]]
                    row = read_races(self.frame, self.rows, [], "", lambda crops: batches.pop(0))[0]
                self.assertEqual((row["ocr_title"], row["ocr_title_retry"], row["title_sid"]), ("경쥬", "경주", expected))

    def test_cherry_title_requires_cap_neck_and_separate_feet(self):
        title = np.full((16, 46, 3), 255, dtype=np.uint8)
        title[:8, :14] = title[:, 16:29] = title[:, 32:46] = 0
        title[9, 3:12] = title[10:13, 9:12] = 0
        title[13:, 2:6] = title[13:, 11:14] = 0
        self.assertTrue(cherry_title_pixels(title))
        no_cap = title.copy()
        no_cap[9] = 255
        self.assertFalse(cherry_title_pixels(no_cap))
        joined = title.copy()
        joined[13:, :14] = 0
        self.assertFalse(cherry_title_pixels(joined))
        self.assertFalse(cherry_title_pixels(title[:, :30]))

    def test_g1_pixel_evidence_never_replaces_an_existing_title(self):
        entries = {1: (10, "벚꽃상", "grade_g1", None), 2: (20, "벗꽃상", "grade_g1", None)}
        for names, raw, badge, pixels, expected in (
            ({"벚꽃상": {1}}, "벗꽃상", "GI", True, 1),
            ({"벚꽃상": {1}}, "벌꽃상", "GI", False, None),
            ({"벚꽃상": {1}}, "벌꽃상", "OP", True, None),
            ({"벚꽃상": {1}}, "다른 이름", "GI", True, None),
            ({"벚꽃상": {1, 2}}, "벗꽃상", "GI", True, None),
            ({"벚꽃상": {1}, "벗꽃상": {2}}, "벗꽃상", "GI", True, 2),
        ):
            with self.subTest(names=names, raw=raw, badge=badge, pixels=pixels):
                with mock.patch("races.race_catalog", return_value=(entries, names)), mock.patch(
                    "races.cherry_title_pixels", return_value=pixels
                ):
                    row = read_races(self.frame, self.rows, [], "", lambda _: [(raw, 1), (badge, 1)])[0]
                self.assertEqual(row["title_sid"], expected)
                self.assertEqual(row["ocr_title"], raw)

    def test_missing_placing_is_not_interpreted_as_loss(self):
        with mock.patch("races.race_catalog", return_value=({}, {})), self.assertRaisesRegex(ValueError, "Incomplete"):
            read_races(self.frame, self.rows[:2], [], "", None)

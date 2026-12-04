"""Exercise ambiguous KR race titles and independently observed grade/win evidence."""
from unittest import TestCase, mock

import numpy as np

from races import badge_grade, read_races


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

    def test_missing_placing_is_not_interpreted_as_loss(self):
        with mock.patch("races.race_catalog", return_value=({}, {})), self.assertRaisesRegex(ValueError, "Incomplete"):
            read_races(self.frame, self.rows[:2], [], "", None)

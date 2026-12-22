"""Exercise ambiguous KR race titles and independently observed grade/win evidence."""
from unittest import TestCase, mock

import numpy as np

from kr_campaign import make_result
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

    def test_scores_follow_repeated_titles_missing_badge_and_sparse_course_reads(self):
        frame = np.tile(self.frame, (3, 1, 1))
        predictions = []
        for i in range(3):
            y = i * 200
            predictions.extend([prediction("race_title", y + 36, y + 56),
                                prediction("race_place", y + 73, y + 93),
                                prediction("race_position", y + 42, y + 134, i)])
        batches = iter([[("같은이름", .80), ("미등록", .15), ("같은이름", .91),
                         ("GI", .59), ("", None), ("G1", 0)],
                        [("서울", .34), ("기타", .81)]])
        with mock.patch("races.race_catalog", return_value=(self.entries, {"같은이름": {8, 9}})):
            rows = read_races(frame, predictions, [], "", lambda _: next(batches))
        self.assertEqual([r["ocr_scores"] for r in rows], [
            {"ocr_title": .80, "ocr_badge": .59, "ocr_course": .34},
            {"ocr_title": .15, "ocr_badge": None},
            {"ocr_title": .91, "ocr_badge": 0, "ocr_course": .81},
        ])
        for row in rows:
            self.assertEqual(set(row["ocr_scores"]), {k for k in row if k.startswith("ocr_") and k != "ocr_scores"})
        self.assertEqual([(r["grade"], r["title_sid"], r["title_gid"], r["position"]) for r in rows],
                         [("G1", 9, 126, 1), (None, None, None, 2), ("G1", None, None, 3)])
        record = {"races": [{"position": n} for n in (1, 2, 3)]}
        fields = {"race_summary": {"status": "resolved", "value": {"races": 3, "wins": 1}}}
        report, derived = make_result(record, fields, rows)
        self.assertIsNone(derived)
        self.assertEqual(report["g1_wins"], 1)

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
                    batches = [[("경쥬", .31), ("G3", .99)], [("경주", .76)]]
                    row = read_races(self.frame, self.rows, [], "", lambda crops: batches.pop(0))[0]
                self.assertEqual(row["ocr_scores"], {"ocr_title": .31, "ocr_badge": .99, "ocr_title_retry": .76})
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

    def test_bit_requires_vowel_arm_clear_gap_and_valid_catalog(self):
        # Synthetic mask with the vowel stem continuing through the gap.
        title = np.full((23, 52, 3), 255, dtype=np.uint8)
        first = title[3:19, 2:16]
        first[:8, :7] = first[:9, 12:] = first[4:6, 9:] = 0
        first[9, 3:12] = first[10:13, 9:12] = 0
        first[13:, 2:6] = first[13:, 11:14] = 0
        title[3:19, 19:33] = title[3:19, 36:50] = 0
        self.rows[2]["prediction"]["label"] = 0

        def read(crop, badge="GI", names=None, tag="grade_g1"):
            self.frame[34:57, 106:158] = crop
            entries = {1: (10, "벚꽃상", tag, None), 2: (20, "빛꽃상", "grade_g1", None)}
            with mock.patch("races.race_catalog", return_value=(entries, names or {"벚꽃상": {1}})):
                return read_races(self.frame, self.rows, [], "", lambda _: [("빛꽃상", .7499), (badge, 1)])[0]

        row = read(title)
        self.assertEqual((row["status"], row["title_sid"], row["name_ko"]), ("resolved", 1, "벚꽃상"))
        self.assertEqual((row["ocr_title"], row["ocr_scores"]["ocr_title"]), ("빛꽃상", .7499))
        self.assertEqual(row["title_evidence"], "eo_and_final_jieut_in_title_crop")
        self.assertEqual(read(title, names={"빛꽃상": {2}, "벚꽃상": {1}})["title_sid"], 2)
        self.assertIsNone(read(title, names={"벚꽃상": {1, 2}})["title_sid"])
        self.assertIsNone(read(title, badge="OP")["title_sid"])
        self.assertIsNone(read(title, tag="grade_g3")["title_sid"])

        no_arm = title.copy()
        no_arm[7:9, 11:14] = 255
        extra_stroke = title.copy()
        extra_stroke[11, 8:11] = 0
        detached = title.copy()
        detached[7:9, 13] = 255
        clipped = title.copy()
        clipped[:3, 2:9] = 0
        for crop in (no_arm, extra_stroke, detached, clipped):
            self.assertTrue(cherry_title_pixels(crop))
            pending = read(crop)
            self.assertEqual((pending["status"], pending["title_sid"]), ("unresolved", None))
            self.assertEqual((pending["grade"], pending["position"]), ("G1", 1))
        # A single connected bridge is valid when both neighboring rows
        # keep the strip between the consonant and stem clear.
        connected = title.copy()
        connected[3:12, 9:14] = 255
        connected[7, 9:14] = 0
        row = read(connected)
        self.assertEqual((row["status"], row["title_sid"], row["name_ko"]), ("resolved", 1, "벚꽃상"))
        self.assertEqual((row["ocr_title"], row["ocr_scores"]["ocr_title"]), ("빛꽃상", .7499))
        self.assertEqual(row["title_evidence"], "eo_and_final_jieut_in_title_crop")
        self.assertEqual(read(connected, names={"빛꽃상": {2}, "벚꽃상": {1}})["title_sid"], 2)
        self.assertIsNone(read(connected, names={"벚꽃상": {1, 2}})["title_sid"])
        self.assertIsNone(read(connected, badge="OP")["title_sid"])

        missing_bridge = connected.copy()
        missing_bridge[7, 9:14] = 255
        detached_bridge = connected.copy()
        detached_bridge[7, 13] = 255
        filled_strip = connected.copy()
        filled_strip[6, 9:14] = 0
        extra_connected_stroke = connected.copy()
        extra_connected_stroke[11, 8:11] = 0
        clipped_connected = connected.copy()
        clipped_connected[:3, 2:9] = 0
        for crop in (missing_bridge, detached_bridge, filled_strip, extra_connected_stroke, clipped_connected):
            pending = read(crop)
            self.assertEqual((pending["status"], pending["title_sid"]), ("unresolved", None))
            self.assertEqual((pending["grade"], pending["position"]), ("G1", 1))

        self.frame = np.pad(self.frame, ((0, 0), (0, 77), (0, 0)), constant_values=255)
        self.assertIsNone(read(title)["title_sid"])
        self.assertIsNone(read(connected)["title_sid"])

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

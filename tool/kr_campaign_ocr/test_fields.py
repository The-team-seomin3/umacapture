import json
from pathlib import Path
import unittest

import numpy as np

from fields import match_scenario, parse_date, parse_fans, parse_race_summary, read_fields


class CampaignFieldsTest(unittest.TestCase):
    def test_fans_require_complete_number_and_korean_unit(self):
        self.assertEqual(parse_fans("1,234 명"), 1234)
        self.assertEqual(parse_fans("0명"), 0)
        for raw in ["1,23명", "1,O00명", "123", "-1명", "1.234명", "123명 부터"]:
            with self.subTest(raw=raw):
                self.assertIsNone(parse_fans(raw))

    def test_race_summary_is_a_complete_plausible_record(self):
        self.assertEqual(parse_race_summary("10 전 9 승"), {"races": 10, "wins": 9})
        self.assertEqual(parse_race_summary("0전0승"), {"races": 0, "wins": 0})
        for text in ["3전 4승", "3전", "전4승", "32 32", "1전 1승 1패"]:
            self.assertIsNone(parse_race_summary(text))

    def test_calendar_parse(self):
        self.assertEqual(parse_date("2024 / 2 / 29"), "2024/02/29")
        for raw in ["2023/02/29", "2025/13/01", "2024/02/29 AI", "2025/1O/10"]:
            with self.subTest(raw=raw):
                self.assertIsNone(parse_date(raw))

    def test_scenario_uses_current_label_order_and_unique_evidence(self):
        english = "Canonical title\n-Shared subtitle-"
        other = "Other title"
        labels = [other, english]
        aliases = {english: ["첫 번째 제목"]}
        self.assertEqual(match_scenario(["첫번째제목"], labels, aliases), 1)
        self.assertEqual(match_scenario(["-SHARED SUBTITLE-"], labels[::-1], aliases), 0)
        self.assertIsNone(match_scenario(["Other title", "-Shared subtitle-"], labels, aliases))
        self.assertIsNone(match_scenario(["Shared subtitl"], labels, aliases))
        self.assertIsNone(match_scenario(["없는 제목"], labels, aliases))

    def test_shipped_aliases_match_korean_titles_with_reordered_module(self):
        aliases = json.loads(Path(__file__).with_name("scenario_aliases.v1.json").read_text(encoding="utf-8"))
        labels = list(reversed(aliases))
        for index, title in enumerate(labels):
            for alias in aliases[title]:
                self.assertEqual(match_scenario(alias.splitlines(), labels, aliases), index)
        canonical = "グランドマスターズ\n-グランドマスターズではない別のタイトル-"
        self.assertIsNone(match_scenario(["그랜드 마스터즈"], [canonical], aliases))

    def test_duplicate_and_absent_labels_remain_unresolved(self):
        image = np.full((100, 200, 3), 32, dtype=np.uint8)
        rect = {"top_left": {"x": 5, "y": 5}, "bottom_right": {"x": 50, "y": 15}}
        rows = [{"model": "campaign_field", "rect": rect}] * 2
        def ocr(crops):
            self.assertEqual(len(crops), 2)
            return [("획득 팬 수", 1)] * 2
        result = read_fields(image, rows, {"campaign_tab": {"campaign_record": {}}}, ocr, [])
        self.assertEqual(result["fans"]["reason"], "duplicate_label")
        self.assertEqual(result["trained_date"]["reason"], "missing_label")
        self.assertTrue(all(row["value"] is None for row in result.values()))


    def test_inheritance_duplicate_registration_label_and_unrelated_date(self):
        image = np.full((100, 200, 3), 32, dtype=np.uint8)
        rows = [{"model": "campaign_field",
                 "rect": {"top_left": {"x": 5, "y": y}, "bottom_right": {"x": 50, "y": y + 10}}}
                for y in (10, 30, 50)]
        def ocr(crops):
            self.assertEqual(len(crops), 3)
            return [("등록일", 1), ("등 록 일", 1), ("육성일", 1)]
        result = read_fields(image, rows, {"campaign_tab": {"campaign_record": {}}},
                             ocr, [], inheritance_only=True)
        self.assertEqual(set(result), {"scenario", "registration_date"})
        self.assertEqual(result["registration_date"]["reason"], "duplicate_label")
        self.assertIsNone(result["registration_date"]["value"])
        self.assertEqual(result["scenario"]["reason"], "missing_label")


    def test_selected_scenario_label_is_scoped_to_inheritance(self):
        image = np.full((100, 200, 3), 32, dtype=np.uint8)
        rows = [{"model": "campaign_field",
                 "rect": {"top_left": {"x": 5, "y": y}, "bottom_right": {"x": 50, "y": y + 10}}}
                for y in (10, 30)]
        def ocr(crops):
            self.assertEqual(len(crops), 2)
            return [("선택 시나리오", 1), ("선택시나리오", 1)]
        config = {"campaign_tab": {"campaign_record": {}}}
        inheritance = read_fields(image, rows, config, ocr, [], inheritance_only=True)
        standard = read_fields(image, rows, config, ocr, [])
        self.assertEqual(inheritance["scenario"]["reason"], "duplicate_label")
        self.assertEqual(standard["scenario"]["reason"], "missing_label")
        self.assertIsNone(inheritance["scenario"]["value"])
        self.assertIsNone(standard["scenario"]["value"])


if __name__ == "__main__":
    unittest.main()

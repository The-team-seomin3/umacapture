import unittest

from kr_campaign import make_result


class CampaignResultTests(unittest.TestCase):
    def setUp(self):
        self.record = {"races": [{"title": 9, "position": 1}], "scenario": {"id": 7}, "fans": 999}
        self.row = {"title_sid": 2, "grade": "G1", "position": 1, "status": "resolved"}
        self.fields = {
            key: {"status": "resolved", "value": value} for key, value in
            (("fans", 0), ("scenario", 0), ("trained_date", "2025/01/01"), ("race_summary", {"races": 1, "wins": 1}))
        }

    def test_resolved_zero_values_and_independent_record(self):
        report, result = make_result(self.record, self.fields, [self.row])
        self.assertEqual((0, 0, 2), (result["fans"], result["scenario"]["id"], result["races"][0]["title"]))
        self.assertEqual(report["g1_wins"], 1)
        self.assertEqual(self.record["races"][0]["title"], 9)

    def test_pending_identity_preserves_badge_but_blocks_record(self):
        report, result = make_result(self.record, self.fields, [dict(self.row, status="unresolved", title_sid=None)])
        self.assertEqual(report["g1_wins"], 1)
        self.assertIsNone(result)

    def test_missing_race_is_not_reported_as_complete(self):
        self.fields["race_summary"]["value"]["races"] = 2
        report, result = make_result(self.record, self.fields, [self.row])
        self.assertIsNone(report["g1_wins"])
        self.assertFalse(report["complete"])
        self.assertIsNone(result)

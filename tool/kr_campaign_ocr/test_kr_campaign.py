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


class CampaignProducerRegistrationTest(unittest.TestCase):
    """Actual run path on synthetic source geometry with mocked OCR/model only."""
    def setUp(self):
        import argparse
        import json
        from pathlib import Path
        import tempfile

        import cv2
        import numpy as np

        import kr_campaign as campaign

        self.campaign = campaign
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.capture = self.root / "capture"
        self.module = self.root / "module"
        self.capture.mkdir()
        self.module.mkdir()
        self.image = np.full((140, 160, 3), 32, dtype=np.uint8)
        self.assertTrue(cv2.imwrite(str(self.capture / "campaign.png"), self.image))
        self.version = {"region": "JPN", "recognizer_version": "fixture"}
        aliases = json.loads(Path(campaign.__file__).with_name("scenario_aliases.v1.json").read_text())
        self.scenarios = list(aliases)
        self.island = self.scenarios.index("無人島へようこそ\n-DESIGN YOUR ISLAND-")
        self.write(self.module / "version_info.json", self.version)
        self.write(self.module / "labels.json", {"scenario.name": self.scenarios})
        self.write(self.module / "race_title_info.json", [{"sid": 2, "tags": ["grade_g1"]}])
        self.write(self.capture / "campaign.json", {"intersection": self.rect(0, 0, 160, 140)})
        self.config = self.root / "config.json"
        cfg = {k: {"rect": self.rect(.5, 0, .9, .1)} for k in ("scenario", "trained_date", "fans_value")}
        cfg["campaign_field"] = {"rect": self.rect(.1, 0, .3, .1)}
        self.write(self.config, {"campaign_tab": {"campaign_record": cfg}})
        self.master = self.root / "master.mdb"
        self.master.write_bytes(b"synthetic master pin")
        self.model = self.root / "model.onnx"
        self.model.write_bytes(b"synthetic model pin")
        self.args = argparse.Namespace(capture=self.capture, module=self.module, config=self.config,
            master=self.master, master_sha256=campaign.korean_ocr.digest(self.master), model=self.model,
            output=self.root / "out")

    @staticmethod
    def rect(x, y, right, bottom):
        return {"top_left": {"x": x, "y": y}, "bottom_right": {"x": right, "y": bottom}}

    def write(self, path, value):
        import json
        path.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")

    def prepare(self, layout, positions):
        record = {"metadata": {**self.version, "record_type": layout, "captured_date": "2026/12/19"},
                  "races": [], "fans": 0, "scenario": {"id": 0},
                  "trained_date": "2026/11/01" if layout == "Standard" else ""}
        rows = [{"model": "campaign_field", "rect": self.rect(20, y, 40, y + 10),
                 "prediction": {"label": 0, "confidence": 0.9}} for y in positions]
        if layout == "Standard":
            record["races"] = [{"title": 9, "position": 1}]
            rows.append({"model": "race_title", "prediction": {"label": 9}})
        self.write(self.capture / "record.json", record)
        self.write(self.capture / "prediction.json", {"campaign_tab": rows})
        return record

    def run_case(self, values, *, standard=False):
        from contextlib import redirect_stdout
        import io
        import json
        import sys
        from unittest.mock import patch

        before = {p: p.read_bytes() for p in [*self.capture.iterdir(), *self.module.iterdir(),
                                             self.config, self.master, self.model]}
        readings = iter(values)

        def ocr(crops, model):
            self.assertEqual(model, self.model)
            return [(next(readings), 1.0) for _ in crops]

        row = {"title_sid": 2, "grade": "G1", "position": 1, "status": "resolved"}
        with patch.object(self.campaign.korean_ocr, "MODEL_SHA256",
                          self.campaign.korean_ocr.digest(self.model)), \
                patch.object(self.campaign.korean_ocr, "recognize", side_effect=ocr), \
                patch.object(self.campaign, "read_races", return_value=[row],
                             side_effect=None if standard else AssertionError("No inheritance race read")), \
                patch.object(self.campaign, "read_strategies", return_value=[None],
                             side_effect=None if standard else AssertionError("No inheritance strategy read")):
            stream = io.StringIO()
            cli_args = [self.campaign.__file__]
            for key, value in vars(self.args).items():
                cli_args.extend(("--" + key.replace("_", "-"), str(value)))
            with redirect_stdout(stream), patch.object(sys, "argv", cli_args):
                code = self.campaign.main()
        self.assertIsNone(next(readings, None))
        report = json.loads((self.args.output / "campaign-review.json").read_text())
        self.assertEqual({p: p.read_bytes() for p in before}, before)
        self.assertEqual(report["inputs_sha256"]["record.json"],
                         self.campaign.korean_ocr.digest(self.capture / "record.json"))
        return code, report, json.loads(stream.getvalue())

    def test_inheritance_island_and_registration_different_from_capture(self):
        self.prepare("InheritanceOnly", [10, 30, 50, 90])
        code, report, stdout = self.run_case([
            "통산 성적", "획득 팬 수", "선택 시나리오", "등록일",
            "무인도에 어서 오세요", "-DESIGN YOUR ISLAND-", "2026/11/30",
        ])
        self.assertEqual(code, 0)
        self.assertEqual(set(report), {"schema_version", "record_type", "complete", "fields", "inputs_sha256"})
        self.assertEqual(stdout, {"complete": True, "record_type": "InheritanceOnly"})
        self.assertEqual(set(report["fields"]), {"scenario", "registration_date"})
        self.assertEqual(report["fields"]["scenario"]["value"], self.island)
        self.assertEqual(report["fields"]["scenario"]["evidence"][0]["text"], "선택 시나리오")
        self.assertEqual(report["fields"]["registration_date"]["value"], "2026/11/30")
        self.assertEqual(report["fields"]["registration_date"]["evidence"][0]["text"], "등록일")
        self.assertFalse((self.args.output / "record-kr-campaign.json").exists())

    def test_inheritance_positive_zero_and_missing_registration(self):
        self.prepare("InheritanceOnly", [20, 40])
        code, report, _ = self.run_case(["육성시나리오", "육성일", "Make a new track!!"])
        self.assertEqual(code, 2)
        self.assertEqual(report["fields"]["scenario"]["value"], 0)
        self.assertEqual(report["fields"]["scenario"]["status"], "resolved")
        self.assertEqual(report["fields"]["registration_date"]["reason"], "missing_label")
        self.assertIsNone(report["fields"]["registration_date"]["value"])

    def test_inheritance_conflicting_titles_and_invalid_registration(self):
        self.prepare("InheritanceOnly", [20, 62])
        code, report, _ = self.run_case([
            "선택시나리오", "등록일", "Make a new track!!", "-DESIGN YOUR ISLAND-", "2026/02/30",
        ])
        self.assertEqual(code, 2)
        self.assertTrue(all(v["status"] == "unresolved" for v in report["fields"].values()))
        self.assertFalse((self.args.output / "record-kr-campaign.json").exists())

    def test_inheritance_selected_scenario_positive_zero(self):
        self.prepare("InheritanceOnly", [20, 40])
        code, report, _ = self.run_case(["선택 시나리오", "등록일", "Make a new track!!", "2026/11/30"])
        self.assertEqual(code, 0)
        self.assertEqual(report["fields"]["scenario"]["value"], 0)
        self.assertEqual(report["fields"]["scenario"]["status"], "resolved")
        self.assertEqual(report["fields"]["registration_date"]["value"], "2026/11/30")
        self.assertFalse((self.args.output / "record-kr-campaign.json").exists())

    def test_inheritance_mixed_scenario_labels_are_duplicate(self):
        self.prepare("InheritanceOnly", [10, 30, 50])
        code, report, _ = self.run_case(["육성 시나리오", "선택 시나리오", "등록일", "2026/11/30"])
        self.assertEqual(code, 2)
        self.assertEqual(report["fields"]["scenario"]["reason"], "duplicate_label")
        self.assertIsNone(report["fields"]["scenario"]["value"])
        self.assertEqual(report["fields"]["registration_date"]["value"], "2026/11/30")

    def test_inheritance_missing_scenario_label_never_uses_native_zero(self):
        self.prepare("InheritanceOnly", [20, 40])
        code, report, _ = self.run_case(["선택", "등록일", "2026/11/30"])
        self.assertEqual(code, 2)
        self.assertEqual(report["fields"]["scenario"]["reason"], "missing_label")
        self.assertIsNone(report["fields"]["scenario"]["value"])
        self.assertEqual(report["fields"]["registration_date"]["value"], "2026/11/30")

    def test_standard_keeps_existing_result_and_exact_registration_read(self):
        import json
        original = self.prepare("Standard", [10, 30, 50, 70])
        code, report, stdout = self.run_case([
            "통산성적", "획득팬수", "육성시나리오", "등록일",
            "1전1승", "0명", "Make a new track!!", "2026/11/30",
        ], standard=True)
        self.assertEqual(code, 0)
        self.assertTrue(report["complete"])
        self.assertEqual(report["g1_wins"], 1)
        self.assertEqual(report["fields"]["registration_date"]["value"], "2026/11/30")
        self.assertEqual(report["fields"]["trained_date"]["value"], "2026/11/30")
        self.assertEqual(original["trained_date"], "2026/11/01")
        self.assertEqual(stdout, {"complete": True, "races": 1, "g1_wins": 1})
        derived = json.loads((self.args.output / "record-kr-campaign.json").read_text())
        self.assertEqual(derived["metadata"], original["metadata"])
        self.assertEqual(derived["trained_date"], "2026/11/30")
        self.assertNotIn("registration_date", derived)

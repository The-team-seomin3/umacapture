import unittest

import numpy as np

from kr_numeric import FIELDS, read_fields, reading_value


class NumericHeaderTests(unittest.TestCase):
    def setUp(self):
        self.image = np.zeros((60, 120, 3), dtype=np.uint8)
        self.record = {"evaluation_value": 1000, "status": dict.fromkeys(FIELDS[1:], 1234)}
        self.predictions = []
        for index, _ in enumerate(FIELDS):
            x, y = (0, 0) if index == 0 else ((index - 1) * 20, 30)
            self.predictions.append({
                "model": "evaluation_value" if index == 0 else "status_value",
                "prediction": {"label": 1000 if index == 0 else 1234},
                "rect": {"top_left": {"x": x, "y": y}, "bottom_right": {"x": x + 20, "y": y + 15}},
            })

    def read(self, recognize):
        return read_fields(self.record, {"status_header": self.predictions}, self.image, recognize)

    def test_agreement_on_source_pixels_changes_only_supported_values(self):
        def recognize(crops):
            self.assertEqual(len(crops), 12)
            self.assertGreater(crops[3].shape[0], crops[2].shape[0])
            vals = ["1,000", "1234", "1234", "1234", "1034", "0"]
            return [(v, 0.98) for v in vals for _ in range(2)]
        result = self.read(recognize)
        self.assertEqual(result["guts"]["native"], 1234)
        self.assertEqual(result["guts"]["value"], 1034)
        self.assertEqual(result["speed"]["value"], 1234)
        self.assertEqual(result["intelligence"]["value"], 0)
        self.assertEqual(result["evaluation_value"]["readings"], ["1,000", "1,000"])

    def test_weak_or_disagreeing_views_withhold_only_affected_fields(self):
        initial = [("1000", 1), ("1100", 1), ("1234", .8), ("1234", .99)] + [("1234", 1)] * 8
        batches = iter([initial, [("1234", .80)], [("1234", .89)]])
        result = self.read(lambda _: next(batches))
        for name in ("evaluation_value", "speed"):
            self.assertEqual((result[name]["status"], result[name]["value"]), ("unresolved", None))
        self.assertEqual(result["power"]["value"], 1234)

    def test_agreeing_weak_read_needs_second_confident_view(self):
        initial = [("1000", .8), ("1000", .99)] + [("1234", 1)] * 10
        for text, expected in (("1000", 1000), ("1001", None)):
            with self.subTest(text=text):
                batches = iter([initial, [(text, .97)]])
                result = self.read(lambda _: next(batches))["evaluation_value"]
                self.assertEqual(result["value"], expected)
                self.assertEqual(result["readings"], ["1000", "1000", text])

    def test_horizontal_retry_requires_unbroken_agreement(self):
        initial = [("1000", .88), ("1000", .99)] + [("1234", 1)] * 10
        for retry, candidate, expected in (
            (("1000", .87), ("1000", .90), 1000),
            (("1000", .87), ("1001", .99), None),
            (("1000", .87), ("1000", .89), None),
            (("1001", .87), None, None),
        ):
            with self.subTest(retry=retry, candidate=candidate):
                batches = iter([initial, [retry]] + ([[candidate]] if candidate else []))
                self.assertEqual(self.read(lambda _: next(batches))["evaluation_value"]["value"], expected)
                self.assertEqual(list(batches), [])

    def test_digit_crops_require_two_confident_integers(self):
        initial = [("111l", .62), ("111l", .72)] + [("1234", 1)] * 10
        for pair, expected in (
            ([("1111", .99), ("1111", .90)], 1111),
            ([("1111", .99), ("111l", .99)], None),
            ([("1111", .99), ("1112", .99)], None),
            ([("1111", .99), ("1111", .899)], None),
        ):
            with self.subTest(pair=pair):
                batches = iter([initial, pair])
                result = self.read(lambda _: next(batches))["evaluation_value"]
                self.assertEqual(result["value"], expected)
                self.assertEqual(result["readings"], ["111l", "111l"] + [text for text, _ in pair])

    def test_numeric_format_does_not_discard_extraneous_characters(self):
        for text in ("1,00", "12pt", "-1", "", "01", "1.2", "1234,567"):
            self.assertIsNone(reading_value(text, 1))
        self.assertIsNone(reading_value("1", float("nan")))

    def test_mismatch_missing_box_and_geometry_rejected(self):
        self.predictions[1]["prediction"]["label"] += 1
        with self.assertRaisesRegex(ValueError, "disagree"):
            self.read(None)
        self.predictions[1]["prediction"]["label"] -= 1
        self.predictions[2], self.predictions[3] = self.predictions[3], self.predictions[2]
        with self.assertRaisesRegex(ValueError, "layout"):
            self.read(None)
        self.predictions.pop()
        with self.assertRaisesRegex(ValueError, "header"):
            self.read(None)

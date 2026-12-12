"""Synthetic two-part words, never reproductions of private capture pixels."""
import unittest

import numpy as np

from strategy import _match, _parts, _word, read_strategies


def box(model, x, y, width, label=0):
    return {"model": model, "prediction": {"label": label},
            "rect": {"top_left": {"x": x, "y": y}, "bottom_right": {"x": x + width, "y": y + 18}}}


class StrategyTest(unittest.TestCase):
    def setUp(self):
        rng = np.random.default_rng(113)
        glyphs = [np.where(rng.random((15, 14, 1)) < .4, 70, 255) for _ in range(6)]
        self.words = []
        for a, b in [(0, 1), (2, 3), (2, 4), (5, 4)]:
            word = np.full((18, 38, 3), 255, np.uint8)
            word[1:16, 4:18] = glyphs[a]
            word[1:16, 20:34] = glyphs[b]
            self.words.append(word)
        self.image = np.full((1050, 656, 3), 255, np.uint8)
        self.rows, self.predictions = [], []
        for x, word in zip([183, 304, 424, 544], self.words):
            self.image[444:462, x - 19:x + 19] = word
        for i, label in enumerate([3, 0, 1, 2]):
            y = 550 + 110 * i
            self.image[y + 72:y + 90, 121:159] = self.words[label]
            self.predictions.extend([box('race_title', 117, y, 180),
                                     box('race_strategy', 121, y + 72, 38, 1),
                                     box('race_turn', 288, y + 72, 220)])
            self.rows.append({"strategy": 1})

    def read(self):
        return read_strategies(self.image, self.predictions, self.rows)

    def test_all_labels_from_image_despite_identical_native_classes(self):
        self.assertEqual(self.read(), [3, 0, 1, 2])
        self.assertEqual(self.rows, [{"strategy": 1}] * 4)

    def test_registration_and_shared_syllables(self):
        words = [_word(word) for word in self.words]
        refs = _parts(words)
        for shift in [(1, 0), (0, -1), (-1, 1)]:
            self.assertEqual(_match(np.roll(words[3], shift, axis=(0, 1)), refs), 3)
        self.assertIsNone(_match((words[1] + words[2]) / 2, refs))
        mixed = words[0].copy()
        mixed[:, 17:] = words[1][:, 17:]
        self.assertIsNone(_match(mixed, refs))

    def test_blank_partial_and_bad_binding_leave_only_affected_rows_unknown(self):
        self.image[622:640, 121:159] = 255
        self.image[732:750, 140:159] = 255
        self.rows[2]['strategy'] = True
        self.assertEqual(self.read(), [None, None, None, 2])
        self.predictions[-1] = box('race_turn', 288, 953, 220)
        self.assertEqual(self.read(), [None] * 4)

    def test_missing_duplicate_or_bad_geometry_cannot_supply_a_guess(self):
        self.predictions[1]['prediction']['label'] = 2
        self.predictions[4] = box('race_strategy', 121, 622, 38, 1)
        self.assertEqual(self.read(), [None, None, 1, 2])
        self.predictions.pop()
        self.assertEqual(self.read(), [None] * 4)

    def test_unavailable_or_ambiguous_header(self):
        self.image[444:462, 164:202] = self.words[1]
        self.assertEqual(self.read(), [None] * 4)
        self.image[444:462] = 255
        self.assertEqual(self.read(), [None] * 4)

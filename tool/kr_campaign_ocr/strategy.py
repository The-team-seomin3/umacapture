"""Read race tactics from the four fixed Korean style labels on the same campaign screen."""
import cv2
import numpy as np

from races import bounds


# Left to right in the aptitude header: 도주, 선행, 선입, 추입.
_STYLE_CENTERS = (0.279, 0.463, 0.647, 0.829)


def _word(crop):
    """Fit the ink of a two-syllable label into a common box with a one-pixel border."""
    gray = cv2.cvtColor(crop, cv2.COLOR_BGR2GRAY)
    ink = gray < 195
    x, y, w, h = cv2.boundingRect(ink.astype(np.uint8))
    if not (0.6 * gray.shape[1] <= w < gray.shape[1] and 0.55 * gray.shape[0] <= h <= gray.shape[0]):
        return None
    if not 0.15 <= ink[y:y + h, x:x + w].mean() <= 0.7:
        return None
    fitted = cv2.resize(gray[y:y + h, x:x + w], (32, 16), interpolation=cv2.INTER_LINEAR)
    return np.pad((255 - fitted).astype(np.float32), 1)


def _vectors(words):
    vectors = np.stack(words).reshape(len(words), -1)
    return vectors / np.maximum(np.linalg.norm(vectors, axis=1, keepdims=True), 1e-6)


def _parts(words):
    return tuple(_vectors([word[:, section] for word in words])
                 for section in (slice(None), slice(None, 17), slice(17, None)))


def _references(image):
    width = image.shape[1]
    # The aptitude row sits above the stitched, scrolling content. Use the same
    # width-relative header geometry as the native style rectangles.
    top, bottom = round(width * 0.674), round(width * 0.707)
    if top < 1 or bottom > image.shape[0] or bottom - top < 12:
        return None
    words = [_word(image[top:bottom, round(width * (x - 0.030)):round(width * (x + 0.030))])
             for x in _STYLE_CENTERS]
    if any(word is None for word in words):
        return None
    refs = _parts(words)
    if np.max(refs[0] @ refs[0].T - np.eye(4)) >= 0.92:
        return None
    return refs


def _match(word, refs):
    # A one-pixel border makes these shifts lossless. Require agreement across
    # viable offsets and evidence for both syllables, including 선행 vs 선입.
    variants = [np.roll(word, (dy, dx), axis=(0, 1))
                for dy in (0, -1, 1) for dx in (0, -1, 1)]
    whole, left, right = (a @ b.T for a, b in zip(_parts(variants), refs))
    winners = whole.argmax(axis=1)
    at = (np.arange(len(variants)), winners)
    margin = whole[at] - np.sort(whole, axis=1)[:, -2]
    eligible = (whole[at] >= 0.90) & (margin >= 0.08) & (left[at] >= 0.85) & (right[at] >= 0.85)
    accepted = set(winners[eligible])
    return int(accepted.pop()) if len(accepted) == 1 else None


def _row_strategy(image, refs, item, turn, race, start, end):
    try:
        x, y, r, b = bounds(image, item)
        _, ty, _, tb = bounds(image, turn)
        label = item["prediction"]["label"]
    except (KeyError, TypeError, ValueError):
        return None
    width = image.shape[1]
    # Both supported block layouts put strategy and turn on the same baseline.
    if (any(type(v) is not int for v in (x, y, r, b, ty, tb)) or
            (y, b) != (ty, tb) or not start <= y < b <= end or
            type(label) is not int or type(race.get("strategy")) is not int or
            label != race["strategy"] or label not in range(4)):
        return None
    if not (0.18 <= x / width <= 0.195 and 0.05 <= (r - x) / width <= 0.065 and
            0.024 <= (b - y) / width <= 0.032):
        return None
    # Include strokes on the edge of a saved crop without entering another race.
    pad = max(1, round(width * 0.003))
    word = _word(image[max(start, y - pad):min(end, b + pad), x - pad:r + pad])
    return _match(word, refs) if word is not None else None


def read_strategies(image, predictions, native_races):
    """Return one nullable value per native race. Never guess from a saved class."""
    unknown = [None] * len(native_races)
    titles = [p for p in predictions if p["model"] == "race_title"]
    items = [p for p in predictions if p["model"] == "race_strategy"]
    turns = [p for p in predictions if p["model"] == "race_turn"]
    if not items or not len(items) == len(titles) == len(turns) == len(native_races):
        return unknown
    refs = _references(image)
    if refs is None:
        return unknown
    # read_races already validated title order and bounds.
    boxes = [bounds(image, title) for title in titles]
    return [
        _row_strategy(image, refs, item, turns[i], native_races[i], boxes[i][3],
                      boxes[i + 1][1] if i + 1 < len(boxes) else image.shape[0])
        for i, item in enumerate(items)
    ]

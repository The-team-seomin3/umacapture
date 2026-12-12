"""Read green skill icons and Korean names from an original standard skill capture."""
import argparse
from collections import defaultdict
from contextlib import closing
import hashlib
import json
from pathlib import Path
import sqlite3
import sys
import unicodedata

import numpy as np

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "kr_factor_ocr"))
import kr_factor_ocr as ocr


def name_key(text):
    return "".join(unicodedata.normalize("NFC", text).replace("・", "·").split())


def green_catalog(master):
    # The green heart skill uses icon 20181 outside the usual status family.
    catalog = defaultdict(set)
    with closing(sqlite3.connect(master.resolve().as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        for skill_id, name in db.execute(
            'SELECT s.id,t.text FROM skill_data s JOIN text_data t ON t."index"=s.id '
            'AND t.category=47 WHERE s.icon_id BETWEEN 10000 AND 19999 OR s.icon_id = 20181'
        ):
            if isinstance(name, str) and name.strip():
                catalog[name_key(name)].add((skill_id, name))
    if not catalog:
        raise ValueError("Missing KR green skill catalog")
    return catalog


def icon_category(crop):
    import cv2

    if crop.size == 0:
        return "unknown"
    hue, saturation, value = cv2.split(cv2.cvtColor(crop, cv2.COLOR_BGR2HSV))
    vivid = (saturation > 90) & (value > 110)
    if (vivid & (hue >= 31) & (hue <= 52)).mean() >= 0.5:
        return "green"
    # Other positively identified icon palettes (orange, cyan and purple).
    for lo, hi in ((8, 25), (85, 111), (125, 158)):
        if (vivid & (hue >= lo) & (hue <= hi)).mean() >= 0.5:
            return "non_green"
    return "unknown"


def ring_suffix(mask):
    """Read only an isolated round final glyph with one or two concentric rings."""
    cols = np.flatnonzero(mask.any(axis=0))
    if not len(cols):
        return "", mask.shape[1]
    last = np.split(cols, np.flatnonzero(np.diff(cols) > 1) + 1)[-1]
    glyph = mask[:, last]
    rows = np.flatnonzero(glyph.any(axis=1))
    glyph = glyph[rows[0]:rows[-1] + 1]
    h, w = glyph.shape
    if not (0.47 * mask.shape[0] <= h <= 0.85 * mask.shape[0] and 0.84 * h <= w <= 1.17 * h):
        return "", mask.shape[1]
    # Across each diameter the ink must be on opposite sides of an empty centre.
    counts = []
    for direction in (glyph, glyph.T):
        mid = direction.shape[0] // 2
        line = direction[mid-1:mid+2].any(axis=0)
        ink = np.flatnonzero(line)
        if not len(ink) or ink[0] > 1 or ink[-1] < len(line) - 2 or line[len(line) // 2]:
            return "", mask.shape[1]
        counts.append(max(
            1 + np.count_nonzero(np.diff(np.flatnonzero(sample)) > 1)
            for sample in (line, direction[mid])
        ))
    if counts not in ([2, 2], [4, 4]):
        return "", mask.shape[1]
    double = counts == [4, 4]
    # Two resolved rings on both axes tolerate one pixel of antialiasing
    # along the curved shoulder. Keep the corner tips clear for both tiers.
    corner = max(2, round(h / 5)) - int(double)
    outside = np.indices((corner, corner)).sum(axis=0) < corner
    if any(view[:corner, :corner][outside].any() for view in
           (glyph, glyph[::-1], glyph[:, ::-1], glyph[::-1, ::-1])):
        return "", mask.shape[1]
    return ("◎" if double else "○"), int(last[0])


def name_views(crop):
    import cv2

    mask = crop[:, :, 1] < 150  # Brown type has darker green than silver or gold plates.
    suffix, end = ring_suffix(mask)
    if not suffix:
        # Confirm a faint double ring only if both lighter masks isolate the same glyph.
        lighter = ring_suffix(crop[:, :, 1] < 160)
        if lighter[0] == "◎" and lighter == ring_suffix(crop[:, :, 1] < 170):
            suffix, end = lighter
    cols = np.flatnonzero(mask[:, :end].any(axis=0))
    if not len(cols):
        return suffix, None
    line = crop[:, max(0, cols[0] - 2):min(end, cols[-1] + 3)]
    return suffix, (line, cv2.copyMakeBorder(line, 2, 2, 2, 2, cv2.BORDER_REPLICATE))


def lookup(readings, suffix, catalog):
    identity, _ = lookup_result(readings, suffix, catalog)
    return identity


def lookup_result(readings, suffix, catalog):
    """Report the first failed name check independently of icon classification."""
    keys = []
    for text, confidence in readings:
        key = name_key(text)
        if not key:
            return (None, None), "empty"
        if not 0.85 <= confidence <= 1.0:
            return (None, None), "low_score"
        if key.endswith(("○", "◎")):
            # The independent ink check must supply any circle tier.
            return (None, None), "unknown_tier"
        keys.append(key + suffix)
    if keys[0] != keys[1]:
        return (None, None), "disagreement"
    if not suffix and any(keys[0] + mark in catalog for mark in ("○", "◎")):
        return (None, None), "unknown_tier"
    matches = catalog.get(keys[0], set())
    if len(matches) != 1:
        return (None, None), "ambiguous" if matches else "unmatched"
    return next(iter(matches)), "matched"


def read_positions(record, predictions, image, catalog, recognize):
    rows = [r for r in predictions["skill_tab"] if r["model"] == "skill"]
    labels = [r["prediction"]["label"] for r in rows]
    native = [r["id"] for r in record["skills"]]
    if not all(type(i) is int and i >= 0 for i in labels + native) or labels != native:
        raise ValueError("Skill record and prediction positions disagree")
    height, width = image.shape[:2]
    results, scans, crops = [], [], []
    # Standard stitched two-column layout. An unsupported/missing row can never
    # establish absence. The end margin and unused last slot guard truncation.
    coverage = bool(rows)
    last_y = None
    for index, row in enumerate(rows):
        a, b = (row["rect"][key] for key in ("top_left", "bottom_right"))
        x, y, right, bottom = a["x"], a["y"], b["x"], b["y"]
        if not all(type(v) is int for v in (x, y, right, bottom)) or not (0 <= x < right <= width and 0 <= y < bottom <= height):
            raise ValueError("Invalid skill rectangle")
        h = bottom - y
        bound = (abs(x / width - (0.5685 if index % 2 else 0.1037)) < 0.004
                 and abs((right - x) / width - 0.3685) < 0.005
                 and abs(h / width - 0.0278) < 0.003
                 and all(pt.get("anchor") == {"h": "ScreenStart", "v": "ScreenStart"} for pt in (a, b)))
        if index == 0:
            coverage &= 0.82 <= y / width <= 0.87
        elif index % 2:
            coverage &= abs(y - last_y) <= width * 0.005
        else:
            coverage &= 0.094 <= (y - last_y) / width <= 0.113
        last_y = y
        category = "unknown"
        if bound and y >= 0.78 * width and y >= round(h / 5) and bottom + round(h / 5) <= height:
            category = icon_category(image[y - round(h / 5):bottom + round(h / 5),
                                           x - round(1.9 * h):x - round(h / 3)])
        coverage &= category != "unknown"
        reason = {"green": "no_view", "non_green": "not_green", "unknown": "unknown_category"}[category]
        evidence = {"readings": [], "suffix": None, "reason": reason}
        result = {"index": index, "category": category, "skill_id": None, "name": None, "name_evidence": evidence}
        results.append(result)
        if category == "green":
            suffix, pair = name_views(image[y:bottom, x:right])
            evidence["suffix"] = suffix or None
            if pair:
                scans.append((result, suffix))
                crops.extend(pair)
    if rows:
        coverage &= 0.29 <= (height - last_y) / width <= 0.36
        if len(rows) % 2:
            # A native truncated last row can still contain a right-hand icon.
            right_x = round(0.5685 * width)
            slot = image[y - round(h / 5):bottom + round(h / 5), right_x - round(1.9 * h):right_x - round(h / 3)]
            # A truly empty slot is the low-saturation uniform list background.
            coverage &= bool(slot.size and slot.min() >= 205 and np.ptp(slot.reshape(-1, 3), axis=0).max() < 20)
    if crops:
        readings = recognize(crops)
        if len(readings) != len(crops):
            raise ValueError("Incomplete skill OCR batch")
        for i, (result, suffix) in enumerate(scans):
            pair = readings[2 * i:2 * i + 2]
            evidence = result["name_evidence"]
            evidence["readings"] = [
                {"role": role, "text": text, "score": score if 0 <= score <= 1 else None}
                for role, (text, score) in zip(("original", "padded"), pair, strict=True)
            ]
            identity, evidence["reason"] = lookup_result(pair, suffix, catalog)
            result["skill_id"], result["name"] = identity
    return results, bool(coverage)


def run(capture, master, master_sha256, model, output):
    import cv2

    if output.exists() or output.resolve().is_relative_to(capture.resolve()):
        raise ValueError("Use a new output directory outside the capture")
    paths = {name: capture / name for name in ("record.json", "prediction.json", "skill.png")}
    inputs = {name: path.read_bytes() for name, path in paths.items()}
    pins = {name: hashlib.sha256(data).hexdigest() for name, data in inputs.items()}
    if ocr.digest(master) != master_sha256 or ocr.digest(model) != ocr.MODEL_SHA256:
        raise ValueError("KR master or OCR model digest mismatch")
    if any(Path(str(master) + suffix).exists() for suffix in ("-wal", "-journal")):
        raise ValueError("Use a standalone immutable KR master snapshot")
    image = cv2.imdecode(np.frombuffer(inputs["skill.png"], np.uint8), cv2.IMREAD_COLOR)
    if image is None:
        raise ValueError("Cannot decode skill image")
    record = json.loads(inputs["record.json"])
    if record["metadata"].get("record_type") in ("InheritanceOnly", "FriendInheritance"):
        raise ValueError("Green skills require a standard capture")
    positions, coverage = read_positions(record, json.loads(inputs["prediction.json"]), image, green_catalog(master),
                                         lambda crops: ocr.recognize(crops, model))
    if (any(ocr.digest(path) != pins[name] for name, path in paths.items())
            or ocr.digest(master) != master_sha256 or ocr.digest(model) != ocr.MODEL_SHA256):
        raise ValueError("Green skill inputs changed during recognition")
    report = {"schema_version": 1, "source_sha256": pins, "kr_master_sha256": master_sha256,
              "model_sha256": ocr.MODEL_SHA256, "coverage_complete": coverage, "positions": positions}
    output.mkdir(parents=True, exist_ok=False)
    with (output / "green-skill-review.json").open("x", encoding="utf-8", newline="\n") as stream:
        json.dump(report, stream, indent=2, ensure_ascii=False)
        stream.write("\n")
    return 0 if coverage and all(p["category"] != "green" or p["skill_id"] is not None for p in positions) else 2


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for flag in ("capture-dir", "kr-master", "model", "output-dir"):
        parser.add_argument("--" + flag, required=True, type=Path)
    parser.add_argument("--master-sha256", required=True)
    args = parser.parse_args()
    try:
        sys.exit(run(args.capture_dir, args.kr_master, args.master_sha256, args.model, args.output_dir))
    except (ValueError, KeyError, IndexError, TypeError, OSError, RuntimeError, sqlite3.Error) as exc:
        sys.exit(str(exc))

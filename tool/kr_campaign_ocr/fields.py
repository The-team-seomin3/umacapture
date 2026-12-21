"""Resolve visible Korean campaign field labels, then read only their corresponding values."""
from __future__ import annotations

from datetime import date
import copy
import json
from pathlib import Path
import re
import unicodedata

import numpy as np


FIELD_LABELS = {"통산성적": "race_summary", "획득팬수": "fans", "육성시나리오": "scenario", "등록일": "registration_date"}
FIELD_CONFIG = {"race_summary": "fans_value", "fans": "fans_value", "scenario": "scenario", "registration_date": "trained_date"}


def label_key(text):
    return "".join(unicodedata.normalize("NFKC", text).split()).casefold()


def parse_fans(text):
    # Require the complete displayed number and Korean unit before interpreting zero.
    match = re.fullmatch(r"(0|[1-9][0-9]*|[1-9][0-9]{0,2}(?:,[0-9]{3})+)\s*명", text.strip())
    if match:
        return int(match[1].replace(",", ""))
    return None


def parse_race_summary(text):
    match = re.fullmatch(r"(0|[1-9][0-9]*)\s*전\s*(0|[1-9][0-9]*)\s*승", text.strip())
    if match:
        races, wins = map(int, match.groups())
        if wins <= races:
            return {"races": races, "wins": wins}
    return None


def parse_date(text):
    match = re.fullmatch(r"([0-9]{4})\s*/\s*([0-9]{1,2})\s*/\s*([0-9]{1,2})", text.strip())
    if not match:
        return None
    try:
        calendar_date = date(*map(int, match.groups()))
    except ValueError:
        return None
    return calendar_date.isoformat().replace("-", "/")


def match_scenario(lines, labels, aliases):
    """Resolve an exact whole title/line, including shared subtitles in the ordered module.

    Optional localized aliases are keyed by the exact canonical module label. Resolving
    its index at use time also works when module order changes.
    """
    keys = {label_key(s) for s in [*lines, "".join(lines)] if s.strip()}
    matches = set()
    for sid, title in enumerate(labels):
        for name in [title, *aliases.get(title, ())]:
            name = name.replace("\\n", "\n")
            candidates = [name, *name.splitlines()]
            if any(label_key(s) in keys for s in candidates if s.strip()):
                matches.add(sid)
    return next(iter(matches)) if len(matches) == 1 else None


def rectangle(prediction):
    rect = prediction["rect"]
    return tuple(rect[corner][axis] for corner in ("top_left", "bottom_right") for axis in ("x", "y"))


def ink_crop(image, box):
    """Trim bright padding from a single line while preserving a margin for OCR."""
    x, y, right, bottom = box
    if not (0 <= x < right <= image.shape[1] and 0 <= y < bottom <= image.shape[0]):
        return None
    crop = image[y:bottom, x:right]
    yy, xx = np.where(np.max(crop, axis=2) < 165)
    if not len(xx):
        return None
    return crop[max(0, yy.min() - 2):yy.max() + 3, max(0, xx.min() - 3):xx.max() + 4]


def read_boxes(image, boxes, ocr):
    values = [("", 0.0)] * len(boxes)
    indexed = [(i, crop) for i, box in enumerate(boxes) if (crop := ink_crop(image, box)) is not None]
    if indexed:
        for (i, _), result in zip(indexed, ocr([crop for _, crop in indexed]), strict=True):
            values[i] = result
    return values


def read_fields(image, predictions, config, ocr, scenario_labels, scenario_aliases=None, *, inheritance_only=False):
    """Return resolved values or explicit unknowns plus OCR evidence for each field."""
    if scenario_aliases is None:
        # Lookup by exact canonical title, never by a cross-region numeric scenario ID.
        alias_file = Path(__file__).with_name("scenario_aliases.v1.json")
        scenario_aliases = json.loads(alias_file.read_text(encoding="utf-8"))
    cfg = config["campaign_tab"]["campaign_record"]
    rectangles = sorted((rectangle(r) for r in predictions if r["model"] == "campaign_field"), key=lambda b: b[1])
    label_boxes = [(x, y - 2, right, bottom + 3) for x, y, right, bottom in rectangles]
    labels = read_boxes(image, label_boxes, ocr)
    # The inheritance screen names the same field 선택 시나리오.
    # Both exact labels share one field so duplicate evidence stays unresolved.
    field_labels = {**FIELD_LABELS, "선택시나리오": "scenario"} if inheritance_only else FIELD_LABELS
    fields = {}
    for field, key in FIELD_CONFIG.items():
        if inheritance_only and field not in ("scenario", "registration_date"):
            continue
        found = [i for i, (s, _) in enumerate(labels) if field_labels.get(label_key(s)) == field]
        result = {"status": "unresolved", "value": None, "evidence": []}
        fields[field] = result
        if len(found) != 1:
            result["reason"] = "duplicate_label" if found else "missing_label"
            continue
        i = found[0]
        x, y, right, bottom = rectangles[i]
        label_cfg = cfg["campaign_field"]["rect"]
        width = (right - x) / (label_cfg["bottom_right"]["x"] - label_cfg["top_left"]["x"])
        value_cfg = cfg[key]["rect"]
        x0, x1 = [x + round((value_cfg[c]["x"] - label_cfg["top_left"]["x"]) * width)
                  for c in ("top_left", "bottom_right")]
        # The value and label share a baseline. Scale the small OCR padding with the field.
        height = bottom - y
        value_top = y + round((value_cfg["top_left"]["y"] - label_cfg["top_left"]["y"]) * width)
        pad = max(1, round(height / 6))
        boxes = [(x0 - pad, value_top - pad, x1 + pad, bottom + pad)]
        if field == "scenario" and i + 1 < len(rectangles):
            # A two-line row is taller than the normal single-line pitch. Limit the
            # second line to its own row even when other fields move or disappear.
            next_top = rectangles[i + 1][1]
            if next_top - y >= 2.7 * height:
                boxes.append((x0 - pad, bottom + pad, x1 + pad, min(next_top - pad, bottom + round(1.5 * height))))
        readings = read_boxes(image, boxes, ocr)
        lines = [s for s, _ in readings]
        if field == "scenario":
            value = match_scenario(lines, scenario_labels, scenario_aliases)
        elif field == "race_summary":
            value = parse_race_summary(lines[0])
        elif field == "fans":
            value = parse_fans(lines[0])
        else:
            value = parse_date(lines[0])
        result["evidence"] = [{"role": "label", "rect": label_boxes[i], "text": labels[i][0], "score": labels[i][1]}]
        for box, (text, score) in zip(boxes, readings, strict=True):
            result["evidence"].append({"role": "value", "rect": box, "text": text, "score": score})
        if value is None:
            result["reason"] = "unresolved_value"
        else:
            result.update(status="resolved", value=value)
    if not inheritance_only:
        # Standard's historical correction used this visible label as trained_date.
        # Preserve its existing output contract and independently expose the label
        # reading as registration_date, never deriving it from stored metadata.
        fields["trained_date"] = copy.deepcopy(fields["registration_date"])
    return fields

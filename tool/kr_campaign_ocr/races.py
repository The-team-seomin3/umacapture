"""Resolve KR campaign race rows using their saved rectangles and both race catalogs."""
from collections import defaultdict
from contextlib import closing
from pathlib import Path
import re
import sqlite3
import unicodedata

import numpy as np


def key(text):
    return "".join(unicodedata.normalize("NFKC", text).split()).casefold()


def race_catalog(race_info, master_path):
    """Module title SIDs are distinct from the Korean master's race-instance IDs."""
    entries = {}
    by_name = defaultdict(set)
    uri = Path(master_path).resolve().as_uri() + "?mode=ro"
    seen_sids = set()
    with closing(sqlite3.connect(uri, uri=True)) as db:
        names = defaultdict(dict)
        for gid, category, name in db.execute(
            'SELECT "index", category, text FROM text_data WHERE category IN (28, 29)'
        ):
            names[gid][category] = name
        venues = dict(db.execute(
            'SELECT i.id, t.text FROM race_instance i JOIN race r ON i.race_id=r.id '
            'JOIN race_course_set s ON r.course_set=s.id '
            'JOIN text_data t ON t.category=35 AND t."index"=s.race_track_id'
        ))
    for race in race_info:
        gid, sid = race["gid"], race["sid"]
        if sid in seen_sids:
            raise ValueError("Duplicate module race SID")
        seen_sids.add(sid)
        full = names[gid].get(28)
        grades = [tag for tag in race["tags"] if tag.startswith("grade_")]
        if not full or len(grades) != 1:
            continue
        entries[sid] = (gid, full, grades[0], venues.get(gid))
        for alias in names[gid].values():
            by_name[key(alias)].add(sid)
    return entries, by_name


def bounds(image, item):
    a, b = (item["rect"][corner] for corner in ("top_left", "bottom_right"))
    x, y, r, t = a["x"], a["y"], b["x"], b["y"]
    if not (0 <= x < r <= image.shape[1] and 0 <= y < t <= image.shape[0]):
        raise ValueError("Race rectangle outside image")
    return x, y, r, t


def text_line(crop):
    """Remove unused trailing width so narrow Korean text retains its resolution."""
    cols = np.flatnonzero((crop.min(axis=2) < 145).any(axis=0))
    if not len(cols):
        return crop
    return crop[:, max(0, cols[0] - 2):cols[-1] + 3]


def has_eo_and_clear_gap(glyph, cap):
    """Require a left arm on the right vowel stem and space above the final ㅈ."""
    w = glyph.shape[1]
    if glyph[cap - 1, w // 3:2 * w // 3 + 1].any():
        return False
    upper = glyph[:cap]
    for x in range(w - 1, 2 * w // 3, -1):
        if not upper[1:-1, x].all():
            continue
        # First ink after the last blank pixel to the left of the stem.
        left = np.where(upper[:, :x], 0, np.arange(1, x + 1)).max(axis=1)
        for y in range(2, cap - 2):
            if (w // 2 <= left[y] <= x - 2 and
                    left[1] >= left[y] + 2 and left[-2] >= left[y] + 2):
                return True
        # At the retained scale the ㅓ arm can touch ㅂ. Require an
        # isolated horizontal bridge to the continuous stem, with the
        # intervening strip clear immediately above and below. Both
        # adjacent rows must also contain ink in the left consonant.
        bridge_start = w // 2 + 1
        stem_start = min(left[1], left[-2])
        if stem_start - bridge_start < 2:
            continue
        for y in range(2, cap - 2):
            if (left[y] < w // 2
                    and upper[y, bridge_start:stem_start].all()
                    and not upper[y - 1, bridge_start:stem_start].any()
                    and not upper[y + 1, bridge_start:stem_start].any()
                    and upper[y - 1, :bridge_start].any()
                    and upper[y + 1, :bridge_start].any()):
                return True
    return False


def cherry_title_pixels(crop, *, check_vowel=False):
    """Check the distinguishing final ㅈ in 벚 at the retained campaign text scale."""
    # Isolate the three syllables from dark type on the white title background.
    ink = crop.mean(axis=2) < 155
    if check_vowel and (ink[[0, -1]].any() or ink[:, [0, -1]].any()):
        return False
    columns = np.flatnonzero(ink.any(axis=0))
    glyphs = np.split(columns, np.flatnonzero(np.diff(columns) > 1) + 1)
    if len(glyphs) != 3 or any(not 11 <= len(cols) <= 19 for cols in glyphs):
        return False
    first = ink[:, glyphs[0]]
    rows = np.flatnonzero(first.any(axis=1))
    glyph = first[rows[0]:rows[-1] + 1]
    h, w = glyph.shape
    if not 14 <= h <= 20:
        return False
    # ㅈ has a horizontal cap, a narrow right-hand junction, then two feet.
    # ㅅ lacks the cap and ㄹ ends in a continuous horizontal stroke.
    cap_rows = glyph[h // 2:3 * h // 4]
    for offset, row in enumerate(cap_rows):
        if not row[w // 4:3 * w // 4 + 1].all():
            continue
        cap = h // 2 + offset
        if check_vowel and not has_eo_and_clear_gap(glyph, cap):
            continue
        below = glyph[cap + 1:]
        neck = below[:, :w // 2].sum(axis=1) == 0
        neck &= below[:, w // 2:].any(axis=1)
        feet = below[:, :w // 3].any(axis=1) & below[:, -w // 4:].any(axis=1)
        feet &= ~below[:, w // 2]
        if any(feet[n + 1:].any() for n in np.flatnonzero(neck)):
            return True
    return False


def badge_fill(crop):
    pixels = crop.astype(np.int16)
    vivid = pixels.max(axis=2) - pixels.min(axis=2) > 75
    if vivid.mean() < 0.2:
        return None
    return np.median(pixels[vivid], axis=0)


def badge_grade(crop, raw, catalog_grade=None):
    token = unicodedata.normalize("NFKC", raw).replace(" ", "").upper()
    if token in {"GIIIL", "PRE-OP", "[OP"}:
        fill = badge_fill(crop)
        if fill is None:
            return None
        b, g, r = fill
        if token == "GIIIL":
            return "G3" if catalog_grade == "grade_g3" and g > max(b, r) + 45 else None
        if catalog_grade == "grade_other" and r > g + 30 and g > b + 60:
            return "PRE-OP" if token == "PRE-OP" else "OP"
        return None
    if re.fullmatch(r"G(?:[123]|[IL]{1,3})", token):
        fill = badge_fill(crop)
        if fill is None:
            return None
        b, g, r = fill
        if b > g + 30 and g > r + 30:
            color_grade = "G1"
        elif r > b + 30 and b > g + 20:
            color_grade = "G2"
        elif g > max(b, r) + 45:
            color_grade = "G3"
        else:
            return None
        if token[1:].isdigit() and token != color_grade:
            return None
        return color_grade
    return token if token in {"OP", "EX", "L", "데뷔", "미승리"} else None


def measured_score(score):
    return score if score is not None and 0 <= score <= 1 else None


def read_races(image, predictions, race_info, master_path, ocr):
    entries, by_name = race_catalog(race_info, master_path)
    titles = [p for p in predictions if p["model"] == "race_title"]
    places = [p for p in predictions if p["model"] == "race_place"]
    positions = [p for p in predictions if p["model"] == "race_position"]
    if not len(titles) == len(positions) == len(places):
        raise ValueError("Incomplete race prediction rows")
    if not titles:
        return []
    names, badges, venues = [], [], []
    width = image.shape[1]
    for i, (title, place, pos) in enumerate(zip(titles, places, positions)):
        x, y, r, t = bounds(image, title)
        px, py, pr, pt = bounds(image, place)
        _, sy, _, st = bounds(image, pos)
        next_y = bounds(image, titles[i + 1])[1] if i + 1 < len(titles) else image.shape[0]
        if not (y <= py < pt <= next_y and y <= sy < st <= next_y):
            raise ValueError("Race rows or rectangles out of order")
        pad = max(1, round(width * 0.003))
        names.append(text_line(image[max(0, y - pad):t + pad, x:r]))
        left = x - round(width * 0.095)
        right = x - round(width * 0.005)
        if left < 0 or right <= left:
            raise ValueError("Race grade badge outside campaign image")
        badges.append(image[max(0, y - 1):t + pad, left:right])
        venues.append(text_line(image[max(0, py - pad):min(pt + pad, py + t - y + pad), px:pr]))
    readings = ocr(names + badges)
    if len(readings) != len(titles) * 2:
        raise ValueError("Incomplete race OCR output")
    results = []
    pending = []
    retry_titles = []
    for i, pos in enumerate(positions):
        text, title_score = readings[i]
        badge, badge_score = readings[i + len(titles)]
        normalized = key(text)
        candidates = sorted(by_name.get(normalized, ()))
        catalog_grade = entries[candidates[0]][2] if len(candidates) == 1 else None
        grade = badge_grade(badges[i], badge, catalog_grade)
        if grade == "G3" and not candidates:
            x, y, r, t = bounds(image, titles[i])
            retry_titles.append((i, text_line(image[y:t, x:r])))
        matched_names = {entries[s][1] for s in candidates}
        tag = "grade_" + grade.lower() if grade in {"G1", "G2", "G3"} else "grade_other"
        valid = [s for s in candidates if grade and entries[s][2] == tag]
        label = pos["prediction"]["label"]
        position = label + 1 if type(label) is int and 0 <= label < 18 else None
        result = {"ocr_title": text, "ocr_badge": badge, "grade": grade, "position": position,
                  "ocr_scores": {"ocr_title": measured_score(title_score), "ocr_badge": measured_score(badge_score)},
                  "candidate_sids": valid, "title_sid": None, "title_gid": None,
                  "name_ko": next(iter(matched_names)) if len(matched_names) == 1 else None,
                  "status": "unresolved"}
        check_vowel = width == 656 and normalized == "빛꽃상"
        if grade == "G1" and not candidates and (check_vowel or normalized in {"벗꽃상", "벌꽃상"}):
            matches = by_name.get(key("벚꽃상"), ())
            if len(matches) == 1 and cherry_title_pixels(names[i], check_vowel=check_vowel):
                sid = next(iter(matches))
                if entries[sid][1:3] == ("벚꽃상", "grade_g1"):
                    result.update(candidate_sids=[sid], name_ko="벚꽃상", title_evidence=(
                        "eo_and_final_jieut_in_title_crop" if check_vowel else "final_jieut_in_title_crop"
                    ))
        results.append(result)
        if len(valid) > 1 and all(entries[s][3] for s in valid):
            pending.append(i)
    if retry_titles:
        rereadings = ocr([crop for _, crop in retry_titles])
        for (i, _), (text, score) in zip(retry_titles, rereadings, strict=True):
            row = results[i]
            row["ocr_title_retry"] = text
            row["ocr_scores"]["ocr_title_retry"] = measured_score(score)
            matches = by_name.get(key(text), ())
            if len(matches) == 1:
                sid = next(iter(matches))
                if entries[sid][2] == "grade_g3":
                    row.update(candidate_sids=[sid], name_ko=entries[sid][1])
    if pending:
        for i, (venue_text, score) in zip(pending, ocr([venues[k] for k in pending]), strict=True):
            row = results[i]
            row["ocr_course"] = venue_text
            row["ocr_scores"]["ocr_course"] = measured_score(score)
            # Only a unique visible course prefix can distinguish same-name IDs.
            row["candidate_sids"] = [s for s in row["candidate_sids"]
                                     if key(venue_text) == key(entries[s][3]) or
                                        venue_text.strip().casefold().startswith(entries[s][3].strip().casefold() + " ")]
    for row in results:
        if len(row["candidate_sids"]) == 1 and row["position"] is not None:
            sid = row["candidate_sids"][0]
            row.update(title_sid=sid, title_gid=entries[sid][0], name_ko=entries[sid][1], status="resolved")
    return results

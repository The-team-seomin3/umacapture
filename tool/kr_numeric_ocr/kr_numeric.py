"""Read a Korean capture's score and five stats from its saved skill-header pixels."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "kr_factor_ocr"))
import kr_factor_ocr as ocr

FIELDS = ("evaluation_value", "speed", "stamina", "power", "guts", "intelligence")


def reading_value(text, confidence):
    if not 0.90 <= confidence <= 1.0 or not re.fullmatch(r"(?:0|[1-9][0-9]*|[1-9][0-9]{0,2}(?:,[0-9]{3})+)", text):
        return None
    return int(text.replace(",", ""))


def observation(role, text, score):
    return {"role": role, "text": text, "score": score if 0 <= score <= 1 else None}


def read_fields(record, predictions, image, recognize):
    numeric = [p for p in predictions["status_header"] if p["model"] in ("evaluation_value", "status_value")]
    if [p["model"] for p in numeric] != ["evaluation_value"] + ["status_value"] * 5:
        raise ValueError("Invalid numeric prediction header")
    height, width = image.shape[:2]
    crops = []
    wider_crops = []
    horizontal_crops = []
    digit_crops = []
    native_values = []
    last_right = 0
    for field, pred in zip(FIELDS, numeric, strict=True):
        native = record[field] if field == "evaluation_value" else record["status"][field]
        label = pred["prediction"]["label"]
        if type(native) is not int or native < 0 or type(label) is not int or native != label:
            raise ValueError("Numeric record and prediction disagree")
        rect = pred["rect"]
        x, y, right, bottom = [rect[corner][axis] for corner in ("top_left", "bottom_right") for axis in ("x", "y")]
        if not all(type(v) is int for v in (x, y, right, bottom)) or not (0 <= x < right <= width and 0 <= y < bottom <= height):
            raise ValueError("Numeric prediction rectangle outside the image")
        if field != "evaluation_value":
            if x < last_right or y < score_bottom:
                raise ValueError("Unexpected numeric prediction layout")
            last_right = right
        else:
            score_bottom = bottom
        pad = max(1, round((bottom - y) / 9))
        crops.extend((image[y:bottom, x:right], image[max(y - pad, 0):min(bottom + pad, height), x:right]))
        wider_pad = pad + 1
        wider_crops.append(image[max(y - wider_pad, 0):min(bottom + wider_pad, height), x:right])
        horizontal_crops.append(image[y:bottom, max(0, x - pad):min(width, right + pad)])
        # Shift the trimmed view by one pixel to check sensitivity to the crop edge.
        digit_crops.append((
            image[y + pad:bottom - pad, x:right],
            image[y + pad + 1:bottom - pad + 1, x:right],
        ))
        native_values.append(native)
    readings = recognize(crops)
    if len(readings) != len(crops):
        raise ValueError("Incomplete numeric OCR batch")
    fields = {}
    retry = []
    digit_retry = []
    horizontal_retry = []
    for i, field in enumerate(FIELDS):
        pair = readings[2 * i:2 * i + 2]
        a, b = (reading_value(text, score) for text, score in pair)
        value = a if a == b else None
        if (a is None) != (b is None) and pair[0][0] == pair[1][0]:
            retry.append((field, wider_crops[i], a if a is not None else b, horizontal_crops[i]))
        elif a is None and b is None and pair[0][0] == pair[1][0] and re.fullmatch(r"[0-9]+l", pair[0][0]):
            if all(crop.size for crop in digit_crops[i]):
                digit_retry.append((field, digit_crops[i]))
        fields[field] = {"status": "resolved" if value is not None else "unresolved", "value": value,
                         "native": native_values[i],
                         "reading_evidence": [observation("original", *pair[0]), observation("padded", *pair[1])]}
    if retry:
        checks = recognize([crop for _, crop, _, _ in retry])
        for (field, wider, expected, horizontal), (text, confidence) in zip(retry, checks, strict=True):
            fields[field]["reading_evidence"].append(observation("wider", text, confidence))
            if reading_value(text, confidence) == expected:
                fields[field].update(status="resolved", value=expected)
            elif text == fields[field]["reading_evidence"][0]["text"] and horizontal.shape[1] > wider.shape[1]:
                horizontal_retry.append((field, horizontal, expected))
    if horizontal_retry:
        checks = recognize([crop for _, crop, _ in horizontal_retry])
        for (field, _, expected), (text, confidence) in zip(horizontal_retry, checks, strict=True):
            fields[field]["reading_evidence"].append(observation("horizontal", text, confidence))
            if reading_value(text, confidence) == expected:
                fields[field].update(status="resolved", value=expected)
    if digit_retry:
        checks = recognize([crop for _, pair in digit_retry for crop in pair])
        for (field, _), first, second in zip(digit_retry, checks[::2], checks[1::2], strict=True):
            fields[field]["reading_evidence"].extend((
                observation("digit", *first), observation("digit_shifted", *second)
            ))
            value = reading_value(*first)
            if value is not None and value == reading_value(*second):
                fields[field].update(status="resolved", value=value)
    for row in fields.values():
        row["readings"] = [item["text"] for item in row["reading_evidence"]]
    return fields


def run(capture, model, output):
    import cv2
    import numpy as np

    if output.exists() or output.resolve().is_relative_to(capture.resolve()):
        raise ValueError("Use a new output directory outside the original capture")
    paths = {name: capture / name for name in ("record.json", "prediction.json", "skill.png")}
    inputs = {name: p.read_bytes() for name, p in paths.items()}
    pins = {name: hashlib.sha256(data).hexdigest() for name, data in inputs.items()}
    pins["model"] = ocr.digest(model)
    if pins["model"] != ocr.MODEL_SHA256:
        raise ValueError("Unknown Korean text model")
    image = cv2.imdecode(np.frombuffer(inputs["skill.png"], dtype=np.uint8), cv2.IMREAD_COLOR)
    if image is None:
        raise ValueError("Cannot decode skill image")
    fields = read_fields(json.loads(inputs["record.json"]), json.loads(inputs["prediction.json"]), image,
                         lambda crops: ocr.recognize(crops, model))
    for name, path in {**paths, "model": model}.items():
        if ocr.digest(path) != pins[name]:
            raise ValueError("Numeric inputs changed during recognition")
    complete = all(row["status"] == "resolved" for row in fields.values())
    report = {"schema_version": 1, "complete": complete, "inputs_sha256": pins, "fields": fields}
    output.mkdir(parents=True, exist_ok=False)
    with (output / "numeric-review.json").open("x", encoding="utf-8", newline="\n") as stream:
        json.dump(report, stream, ensure_ascii=False, indent=2)
        stream.write("\n")
    return 0 if complete else 2


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("capture", "model", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    args = parser.parse_args()
    try:
        sys.exit(run(args.capture, args.model, args.output))
    except (ValueError, KeyError, TypeError, OSError, RuntimeError) as exc:
        sys.exit(str(exc))

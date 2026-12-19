"""Read a completed Korean campaign screen; never write inside the source capture."""
from __future__ import annotations

import argparse
import copy
import json
from pathlib import Path
import sqlite3
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "kr_factor_ocr"))
import kr_factor_ocr as korean_ocr

from fields import read_fields
from races import read_races
from strategy import read_strategies


def read_json(path):
    return json.loads(path.read_bytes())


def write_new(path, value):
    with path.open("x", encoding="utf-8", newline="\n") as stream:
        json.dump(value, stream, ensure_ascii=False, indent=2, allow_nan=False)
        stream.write("\n")


def make_result(record, fields, races):
    if len(record["races"]) != len(races):
        raise ValueError("The number of campaign race readings differs from the native record")
    if any(row["position"] != native["position"] for row, native in zip(races, record["races"])):
        raise ValueError("Race placing differs from the corresponding native record")

    unknown_grades = sum(row["position"] == 1 and row["grade"] is None for row in races)
    observed = sum(row["grade"] == "G1" and row["position"] == 1 for row in races)
    summary = fields["race_summary"]
    coverage = summary["status"] == "resolved" and summary["value"] == {
        "races": len(races), "wins": sum(row["position"] == 1 for row in races)
    }
    complete = coverage and all(row["status"] == "resolved" for row in races) and all(
        fields[key]["status"] == "resolved" for key in ("fans", "scenario", "trained_date")
    )
    report = {
        "schema_version": 1, "complete": complete, "fields": fields, "races": races,
        "race_summary_matches": coverage, "known_g1_wins": observed, "unclassified_wins": unknown_grades,
        "g1_wins": observed if coverage and not unknown_grades else None,
    }
    if not complete:
        return report, None
    derived = copy.deepcopy(record)
    derived["fans"] = fields["fans"]["value"]
    derived["trained_date"] = fields["trained_date"]["value"]
    derived["scenario"]["id"] = fields["scenario"]["value"]
    for target, row in zip(derived["races"], races):
        target["title"] = row["title_sid"]
    return report, derived


def inheritance_result(fields):
    """Field-only result. No race, fans or derivative claims apply to this layout."""
    return {
        "schema_version": 1, "record_type": "InheritanceOnly",
        "complete": all(fields[key]["status"] == "resolved" for key in ("scenario", "registration_date")),
        "fields": fields,
    }


def run(args):
    import cv2
    import numpy as np

    capture = args.capture.resolve(strict=True)
    module = args.module.resolve(strict=True)
    target = args.output.resolve()
    paths = {name: capture / name for name in ("record.json", "prediction.json", "campaign.png", "campaign.json")}
    paths.update({name: module / name for name in ("version_info.json", "race_title_info.json", "labels.json")})
    paths.update(config=args.config.resolve(strict=True), master=args.master.resolve(strict=True),
                 model=args.model.resolve(strict=True))
    paths["scenario_aliases"] = Path(__file__).with_name("scenario_aliases.v1.json")
    if target.exists() or any(target.is_relative_to(folder) for folder in (capture, module)):
        raise ValueError("Use a new output directory outside the source capture and module")
    before = {key: korean_ocr.digest(path) for key, path in paths.items()}
    if before["master"] != args.master_sha256.lower():
        raise ValueError("KR master SHA-256 differs from its supplied pin")
    if before["model"] != korean_ocr.MODEL_SHA256:
        raise ValueError("Korean text model differs from its supported pin")
    record = read_json(paths["record.json"])
    version = read_json(paths["version_info.json"])
    if any(record["metadata"][key] != version[key] for key in ("region", "recognizer_version")):
        raise ValueError("Module and native record version do not agree")
    inheritance_only = record["metadata"].get("record_type") == "InheritanceOnly"
    predictions = read_json(paths["prediction.json"])["campaign_tab"]
    if not inheritance_only:
        native_titles = [r["prediction"]["label"] for r in predictions if r["model"] == "race_title"]
        if native_titles != [r["title"] for r in record["races"]]:
            raise ValueError("Race title history does not correspond to the native record")
    image = cv2.imdecode(np.frombuffer(paths["campaign.png"].read_bytes(), dtype=np.uint8), cv2.IMREAD_COLOR)
    if image is None:
        raise ValueError("Cannot decode campaign image")
    geom = read_json(paths["campaign.json"])["intersection"]
    if (geom["top_left"]["x"], geom["top_left"]["y"]) != (0, 0) or (
        geom["bottom_right"]["x"], geom["bottom_right"]["y"]
    ) != (image.shape[1], image.shape[0]):
        raise ValueError("Unsupported stitched campaign coordinate system")

    def ocr(crops):
        return korean_ocr.recognize(crops, paths["model"])

    fields = read_fields(
        image, predictions, read_json(paths["config"]), ocr, read_json(paths["labels.json"])["scenario.name"],
        inheritance_only=inheritance_only,
    )
    if inheritance_only:
        report, derived = inheritance_result(fields), None
    else:
        race_info = read_json(paths["race_title_info.json"])
        races = read_races(image, predictions, race_info, paths["master"], ocr)
        strategies = read_strategies(image, predictions, record["races"])
        for row, strategy in zip(races, strategies, strict=True):
            row["strategy"] = strategy
        report, derived = make_result(record, fields, races)
    report["inputs_sha256"] = before
    if derived is not None:
        eligible = {item["sid"] for item in race_info if "grade_g1" in item["tags"]}
        grid_count = sum(row["position"] == 1 and row["title"] in eligible for row in derived["races"])
        if grid_count != report["g1_wins"]:
            raise ValueError("Observed badges and canonical G1 count disagree")
    if before != {key: korean_ocr.digest(path) for key, path in paths.items()}:
        raise ValueError("An input changed during campaign recognition")
    target.mkdir(parents=True, exist_ok=False)
    if derived is not None:
        write_new(target / "record-kr-campaign.json", derived)
        report["derived_sha256"] = korean_ocr.digest(target / "record-kr-campaign.json")
    write_new(target / "campaign-review.json", report)
    if inheritance_only:
        print(json.dumps({"complete": report["complete"], "record_type": "InheritanceOnly"}))
        return 0 if report["complete"] else 2
    print(json.dumps({"complete": report["complete"], "races": len(races), "g1_wins": report["g1_wins"]}))
    return 0 if derived is not None else 2


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("capture", "module", "config", "master", "model", "output"):
        parser.add_argument("--" + key, type=Path, required=True)
    parser.add_argument("--master-sha256", required=True)
    args = parser.parse_args()
    try:
        return run(args)
    except (OSError, ValueError, TypeError, KeyError, IndexError, sqlite3.Error) as error:
        print(str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

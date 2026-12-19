"""Register a completed KR factor supplier result for the local management grid."""
from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import tempfile
import zipfile

import kr_factor_export as exporter

GROUPS = ("self", "parent1", "parent2")
SOURCE_FILES = ("record.json", "prediction.json", "factor.json", "factor.png")
RETAINED_FILES = (*SOURCE_FILES, "factor.jpg")
MODULE_FILES = ("factor_info.json", "version_info.json")
PACKAGE_FILES = (*SOURCE_FILES, "skill.json", "skill.png", "campaign.json", "campaign.png", "trainee.jpg")


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def parse(raw):
    def unique(pairs):
        result = {}
        for k, v in pairs:
            require(k not in result, "Duplicate JSON key")
            result[k] = v
        return result

    def invalid(_):
        raise ValueError("Non-finite JSON number")

    return json.loads(raw.decode("utf-8-sig"), object_pairs_hook=unique, parse_constant=invalid)


def no_links(path):
    for part in (path, *path.parents):
        require(not part.is_symlink() and not (hasattr(part, "is_junction") and part.is_junction()),
                "Registration paths must not follow links")


def read(path):
    no_links(path)
    return path.read_bytes()


def hashes(directory, names):
    return {name: digest(read(directory / name)) for name in names}


def key_for(record_id):
    return digest(record_id.encode("utf-8"))


def source_key(capture):
    names = [n for n in PACKAGE_FILES if n != "trainee.jpg" or (capture / n).exists()]
    pins = hashes(capture, names)
    return digest((json.dumps(pins, ensure_ascii=False, sort_keys=True, allow_nan=False) + "\n").encode())


def sha256_pin(value):
    return (isinstance(value, str) and len(value) == 64
            and all(c in "0123456789abcdef" for c in value))


def retained_hashes(capture):
    result = {}
    for name in RETAINED_FILES:
        path = capture / name
        no_links(path)
        result[name] = digest(read(path)) if path.exists() else None
    return result


def capture_binding(root, capture, *, need_package):
    """Read the full original or the archive executor's exact disposition proof."""
    if capture.parent.name == "archive":
        proof_path = root / "kr-results" / "reviewed-factors" / ("archive-" + key_for(capture.name) + ".json")
        no_links(proof_path)
        if proof_path.exists():
            raw = read(proof_path)
            proof = parse(raw)
            require(type(proof) is dict
                    and set(proof) == {"version", "record_id", "source_sha256",
                                       "retained_sha256", "package_source_sha256"}
                    and type(proof["version"]) is int and proof["version"] == 1
                    and proof["record_id"] == capture.name, "Invalid or foreign archive proof")
            source = proof["source_sha256"]
            retained = proof["retained_sha256"]
            package_key = proof["package_source_sha256"]
            require(type(source) is dict and set(source) == set(SOURCE_FILES)
                    and all(sha256_pin(value) for value in source.values()),
                    "Invalid original archive source pins")
            require(type(retained) is dict and set(retained) == set(RETAINED_FILES)
                    and all(value is None or sha256_pin(value) for value in retained.values())
                    and retained["record.json"] == source["record.json"]
                    and retained["prediction.json"] is None,
                    "Invalid retained archive source pins")
            require(package_key is None or sha256_pin(package_key), "Invalid archive package source pin")
            require(retained_hashes(capture) == retained, "Retained archive bytes differ from proof")
            require(not need_package or package_key is not None,
                    "Archive proof lacks original package source pin")
            return source, package_key if need_package else None, digest(raw)
        require(all((capture / name).is_file() for name in SOURCE_FILES),
                "Archive original source files unavailable; disposition proof required")
    # Existing full-source captures (including an unchanged archive) retain
    # the original byte-based path. A disposed archive cannot use this fallback.
    return hashes(capture, SOURCE_FILES), source_key(capture) if need_package else None, None


def review_identity(review_raw, source_pins, module_pins, *, legacy_export=False):
    review = parse(review_raw)
    require(type(review.get("review_version")) is int and review["review_version"] == 1,
            "Unsupported review version")
    require(all(review["coverage"].get(k) is True for k in exporter.COVERAGE),
            "Review coverage incomplete")
    # A prior completed export may predate owner_handoff. Accept it only via
    # its byte-bound validated export receipt, never from a retained draft.
    if not legacy_export or "owner_handoff" in review:
        handoff = review["owner_handoff"]
        require(handoff.get("agent_review_complete") is True
                and all(isinstance(row.get("answer"), str) and row["answer"].strip()
                        for row in handoff["requests"]), "Review owner handoff incomplete")
    bindings = review["bindings"]
    pins = bindings["inputs_sha256"]
    for filename, expected in {**source_pins, **module_pins}.items():
        require(pins.get(filename) == expected, "Review source or module binding mismatch")
    return review, bindings


def completed_export(output, receipt, review_path, source_pins, module_pins):
    raw = read(output)
    receipt_raw = read(receipt)
    value = parse(receipt_raw)
    require(type(value.get("receipt_version")) is int and value["receipt_version"] == 1
            and value.get("artifact_kind") == "validated_export_receipt"
            and value.get("output_region") == "KR", "Expected validated export receipt")
    require(value.get("output_sha256") == digest(raw), "Published output digest mismatch")
    review_raw = read(review_path)
    require(value.get("review_sha256") == digest(review_raw), "Original review digest mismatch")
    review, bindings = review_identity(review_raw, source_pins, module_pins, legacy_export=True)
    require(bindings == value.get("bindings"), "Receipt review bindings differ")
    counts = value["comparison_counts"]
    require(set(counts) == {"matched", "corrected", "unresolved", "error"}
            and all(type(n) is int and n >= 0 for n in counts.values())
            and counts["unresolved"] == counts["error"] == 0
            and counts["matched"] + counts["corrected"] == len(review["rows"])
            and value.get("coverage") == review["coverage"], "Incomplete export receipt")
    return raw, review, digest(review_raw), digest(receipt_raw)


def member(z, name, max_size):
    matches = [x for x in z.infolist() if x.filename == name]
    require(len(matches) == 1 and matches[0].file_size <= max_size, "Invalid package member")
    return z.read(matches[0])


def completed_package(package, package_sha256, review_path, key, source_pins, module_pins):
    # The package receipt binds reviewed bytes to the full source snapshot.
    # The retained exact review supplies the module bindings absent from old packages.
    raw = read(package)
    require(digest(raw) == package_sha256, "Package digest mismatch")
    with zipfile.ZipFile(io.BytesIO(raw)) as outer:
        receipt = parse(member(outer, "owner-identity-receipt.json", 4 * 1024 * 1024))
        records = member(outer, "records.zip", 8 * 1024 * 1024)
    require(type(receipt.get("schema_version")) is int and receipt["schema_version"] == 1,
            "Unsupported package receipt")
    require(digest(records) == receipt.get("records_sha256"), "Package record archive digest mismatch")
    entries = receipt["entries"]
    matches = [(i, row) for i, row in enumerate(entries, 1) if row["source_sha256"] == key]
    require(len(matches) == 1, "Package does not uniquely bind this capture")
    i, row = matches[0]
    with zipfile.ZipFile(io.BytesIO(records)) as inner:
        record_raw = member(inner, f"capture-{i:02}/record-kr.json", 512 * 1024)
    require(row["capture_key"] == "sha256:" + digest(record_raw), "Package record digest mismatch")
    review_raw = read(review_path)
    require(receipt["comparison"]["review_sha256"].get(key) == digest(review_raw),
            "Package review digest mismatch")
    review, _ = review_identity(review_raw, source_pins, module_pins)
    return record_raw, review, digest(review_raw), digest(raw)


def factor_projection(record, raw, review):
    derived = parse(raw)
    exporter.full_record(derived)
    # Readability/applicability only; the completed supplier output is authoritative.
    exporter.validate_allowed_changes(record, derived)
    factors = derived["factors"]
    require(set(factors) == set(GROUPS), "Expected exactly three reviewed factor groups")
    projected = {}
    rows = review["rows"]
    count = 0
    for group in GROUPS:
        projected[group] = []
        for i, factor in enumerate(factors[group], 1):
            sid, star = factor["id"], factor["star"]
            require(type(sid) is int and sid >= 0 and type(star) is int and 1 <= star <= 3,
                    "Invalid reviewed factor row")
            require(count < len(rows), "Review row count mismatch")
            row = rows[count]
            require(row.get("group") == group and type(row.get("index")) is int and row["index"] == i
                    and row.get("decision") in ("verified", "confirmed")
                    and type(row.get("app_sid")) is int and row["app_sid"] == sid
                    and type(row.get("star")) is int and row["star"] == star,
                    "Review and exported factor sequence differ")
            projected[group].append({"id": sid, "star": star})
            count += 1
    require(count == len(rows), "Review row count mismatch")
    return projected


def registration(args):
    root, capture = args.root, args.capture
    require(root.is_absolute() and capture.is_absolute(), "Use absolute local root and capture paths")
    no_links(root)
    no_links(capture)
    require(root.resolve() == root and capture.resolve() == capture, "Use canonical local paths")
    require(capture.parent.parent == root / "storage" / "chara_detail"
            and capture.parent.name in ("active", "archive"), "Capture must belong to the selected local library")
    binding = capture_binding(root, capture, need_package=args.package is not None)
    source_pins, package_source_key, _ = binding
    record_raw = read(capture / "record.json")
    require(digest(record_raw) == source_pins["record.json"], "Source changed")
    record = parse(record_raw)
    exporter.full_record(record)
    meta = record["metadata"]
    record_type = meta.get("record_type", "Standard")
    record_id = meta["record_id"]["self"]
    require(record_type in ("Standard", "InheritanceOnly") and record_id == capture.name,
            "Expected an owned matching Standard or InheritanceOnly record")
    modules = root / "modules"
    module_pins = hashes(modules, MODULE_FILES)
    version = parse(read(modules / "version_info.json"))
    require(all(version[k] == meta[k] for k in ("region", "recognizer_version")),
            "Current module identity differs from source")
    if args.package is not None:
        require(args.package_sha256 is not None and args.output is None and args.receipt is None,
                "Select one completed package and its exact digest")
        raw, review, review_sha, supplier_sha = completed_package(
            args.package, args.package_sha256, args.review, package_source_key, source_pins, module_pins)
        supplier_kind = "handoff_package"
    else:
        require(args.output is not None and args.receipt is not None and args.package_sha256 is None,
                "Select a completed output and its comparison receipt")
        raw, review, review_sha, supplier_sha = completed_export(
            args.output, args.receipt, args.review, source_pins, module_pins)
        supplier_kind = "validated_export_receipt"
    factors = factor_projection(record, raw, review)
    sids = [row["sid"] for row in parse(read(modules / "factor_info.json"))]
    require(all(type(sid) is int and sid >= 0 for sid in sids) and len(sids) == len(set(sids)),
            "Current module has invalid or duplicate SIDs")
    available = set(sids)
    require(all(f["id"] in available for group in factors.values() for f in group),
            "Reviewed SID unavailable in the current module")
    # Never point the grid at external absolute paths. All data needed by it is inline.
    value = {"version": 1, "record_id": record_id, "record_type": record_type,
             "recognizer_version": meta["recognizer_version"], "source_sha256": source_pins,
             "module_sha256": module_pins, "review_sha256": review_sha, "output_sha256": digest(raw),
             "supplier_kind": supplier_kind, "supplier_sha256": supplier_sha, "factors": factors}
    directory = root / "kr-results" / "reviewed-factors"
    no_links(directory)
    directory.mkdir(parents=True, exist_ok=True)
    target = directory / (key_for(record_id) + ".json")
    no_links(target)
    encoded = exporter.encoded(value)
    with exporter.output_lock(target):
        existing = read(target) if target.exists() else None
        require(capture_binding(root, capture, need_package=args.package is not None) == binding
                and hashes(modules, MODULE_FILES) == module_pins,
                "Source or module changed during registration")
        if existing == encoded:
            return {"status": "registered", "registration_sha256": digest(encoded)}
        require((digest(existing) if existing is not None else None) == args.replace_sha256,
                "Conflicting registered result; supply its exact replacement digest")
        stage = None
        try:
            fd, path = tempfile.mkstemp(prefix=".registration-", suffix=".json", dir=directory)
            stage = Path(path)
            with os.fdopen(fd, "wb") as stream:
                stream.write(encoded)
                stream.flush()
                os.fsync(stream.fileno())
            require(read(stage) == encoded, "Registration readback mismatch")
            os.replace(stage, target)
            require(read(target) == encoded, "Published registration readback mismatch")
        finally:
            if stage is not None and stage.exists():
                stage.unlink()
    return {"status": "registered", "registration_sha256": digest(encoded)}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--capture", type=Path, required=True)
    parser.add_argument("--review", type=Path, required=True)
    for name in ("output", "receipt", "package"):
        parser.add_argument("--" + name, type=Path)
    parser.add_argument("--package-sha256")
    parser.add_argument("--replace-sha256")
    args = parser.parse_args(argv)
    try:
        result = registration(args)
    except (ValueError, KeyError, TypeError, OSError, zipfile.BadZipFile) as error:
        print(json.dumps({"status": "error", "message": str(error)}, ensure_ascii=False))
        return 1
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

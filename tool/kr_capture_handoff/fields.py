"""Detached supplier evidence. Trust the approved manifest digest, never an adjacent file alone."""
from collections import Counter
from contextlib import closing
import io
import json
import os
from pathlib import Path
import re
import sqlite3
import tempfile
import zipfile

from .identity import encode, nonempty, require, sha256


def pinned_json(path, expected, label):
    raw = Path(path).read_bytes()
    require(sha256(raw) == expected, f"{label} digest mismatch")

    return parse_json(raw, label)


def parse_json(raw, label):
    def unique(items):
        result = dict(items)
        require(len(result) == len(items), f"Duplicate {label} key")
        return result

    return json.loads(raw, object_pairs_hook=unique)


def dependencies(plan, db, lookup_hash):
    receipt = pinned_json(plan["lookup_receipt"], plan["lookup_receipt_sha256"], "lookup receipt")
    snapshot = db.execute("SELECT source_sha256, sqlite_schema_version, source_region FROM master_snapshot").fetchall()
    source = receipt["master_source_sha256"]
    require(receipt["kind"] == "owned_lookup_preparation"
            and encode([receipt["schema_version"], receipt["master_schema_version"]]) == encode([1, 2])
            and re.fullmatch("sha256:[a-f0-9]{64}", receipt["source_master_id"])
            and re.fullmatch("[a-f0-9]{64}", source)
            and snapshot == [(source, 2, "KR")] and receipt["master_id"] == "sha256:" + lookup_hash,
            "Prepared lookup receipt does not bind this KR snapshot")
    data = pinned_json(plan["mapping"], plan["mapping_sha256"], "SID mapping")
    require(set(data) == {"schema_version", "mapping_namespace", "entries"}
            and encode(data["schema_version"]) == encode(1)
            and re.fullmatch(r"[^\s@]+@[^\s@]+", data["mapping_namespace"])
            and isinstance(data["entries"], list) and data["entries"], "Invalid Scout mapping")
    mapping = {}
    for row in data["entries"]:
        sid, fid = row["sid"], row["representative_factor_id"]
        require(set(row) == {"sid", "representative_factor_id"} and type(sid) is int and sid >= 0
                and type(fid) is int and 0 <= fid < 2**63 and sid not in mapping, "Invalid or duplicate SID")
        mapping[sid] = fid
    return mapping


def factor_ids(db, mapping, groups):
    result = []
    for group in ("self", "parent1", "parent2"):
        for row in groups[group]:
            sid = row["id"]
            require(sid in mapping, f"Missing mapping for SID {sid}")
            selected = db.execute("""
                SELECT f.factor_id FROM factor r JOIN factor f ON r.factor_group_id=f.factor_group_id
                WHERE r.factor_id=? AND f.stars=?""", (mapping[sid], row["star"])).fetchall()
            require(len(selected) == 1, f"Missing or ambiguous selected factor for SID {sid}")
            result.append(selected[0][0])
    return result


def evaluation(record, source, review):
    native = record["evaluation_value"]
    if record["metadata"].get("record_type", "Standard") == "InheritanceOnly":
        require(review is None, "InheritanceOnly cannot have a training review")
        return "inapplicable"
    if review is None:
        return "unverified"
    require(set(review) == {"source_sha256", "field", "native", "checked", "basis", "use"}
            and review["source_sha256"] == source and review["field"] == "evaluation_value"
            and type(native) is int and native >= 0 and encode(review["native"]) == encode(native),
            "Stale training review or wrong source, field or native value")
    checked = review["checked"]
    if review["use"] == "unresolved":
        require(checked is None and review["basis"] in ("unreadable", "conflict"), "Invalid unresolved review")
        return "unresolved"
    require(type(checked) is int and checked >= 0, "Invalid checked training value")
    if review["use"] == "comparison":
        require(review["basis"] in ("ocr", "pixels"), "Invalid comparison basis")
        return "comparison_only"
    require(review["use"] == "display" and review["basis"] == "pixels",
            "Display requires an independent pixel review")
    return "verified" if checked == native else "corrected"


def unpack(package):
    with zipfile.ZipFile(io.BytesIO(package)) as outer:
        names = outer.namelist()
        require(len(names) == 5 and set(names) == {"owner-identity-receipt.json", "records.zip",
                "observations.json", "bridge.json", "character_card_info.json"}, "Unexpected package members")
        receipt = parse_json(outer.read("owner-identity-receipt.json"), "receipt")
        records = outer.read("records.zip")
    require(sha256(records) == receipt["records_sha256"], "Record archive mismatch")
    return receipt, records


def package_bindings(package_bytes):
    """Read the existing receipt contract without entering delivery or registration."""
    receipt, records = unpack(package_bytes)
    require(isinstance(receipt, dict) and type(receipt.get("schema_version")) is int
            and receipt["schema_version"] == 1, "Unsupported package receipt")
    entries = receipt["entries"]
    require(isinstance(entries, list) and 1 <= len(entries) <= 128
            and all(isinstance(entry, dict) for entry in entries), "Invalid package receipt entries")
    sources = [entry.get("source_sha256") for entry in entries]
    # A legacy receipt may pin reviewed bytes without pinning the complete source snapshot.
    if any(source is None for source in sources):
        return []
    require(all(isinstance(source, str) and re.fullmatch(r"[0-9a-f]{64}", source)
                for source in sources) and len(set(sources)) == len(sources), "Invalid package source pins")
    batch = sha256(encode(sorted(sources)))
    require(receipt["batch"] == batch, "Invalid package batch pin")
    expected = [f"capture-{i:02}/record-kr.json" for i in range(1, len(entries) + 1)]
    result = []
    with zipfile.ZipFile(io.BytesIO(records)) as inner:
        names = inner.namelist()
        require(len(names) == len(expected) and set(names) == set(expected), "Unexpected reviewed record members")
        for name, entry in zip(expected, entries):
            raw = inner.read(name)
            key = "sha256:" + sha256(raw)
            require(key == entry["capture_key"], "Invalid reviewed record pin")
            record = parse_json(raw, "reviewed record")
            require(record["metadata"]["format_version"] == "2.0.0", "Unsupported reviewed record format")
            layout = record["metadata"].get("record_type", "Standard")
            require(layout in ("Standard", "InheritanceOnly"), "Unexpected reviewed layout")
            result.append((entry["source_sha256"], key, batch, layout))
    return result


def project_fields(receipt, records, reviews, selected, check_selection):
    """Bind display decisions to packaged observations, with role-specific selection checks."""
    entries = receipt["entries"]
    keys = {entry["capture_key"] for entry in entries}
    require(isinstance(reviews, dict) and reviews.keys() <= keys and all(isinstance(v, dict) for v in reviews.values()),
            "Foreign or malformed field review")
    require(len(entries) == len(keys) and set(selected) == keys, "Duplicate or missing selected record")
    fields, matches, corrections = {}, {}, {}
    counts = Counter()
    with zipfile.ZipFile(io.BytesIO(records)) as inner:
        require(len(inner.namelist()) == len(keys), "Unexpected record count")
        for i, item in enumerate(entries, 1):
            raw = inner.read(f"capture-{i:02}/record-kr.json")
            key, source = item["capture_key"], item["source_sha256"]
            require(key == "sha256:" + sha256(raw), "Reviewed record digest mismatch")
            record = parse_json(raw, "record")
            layout = record["metadata"].get("record_type", "Standard")
            require(layout in ("Standard", "InheritanceOnly"), "Unexpected layout")
            groups = record["factors"]
            ids = selected[key]
            check_selection(record, ids)
            require(encode(item["groups"]) == encode({g: len(v) for g, v in groups.items()}),
                    f"Reviewed row counts disagree at record {i}")
            review = reviews.get(key)
            state = evaluation(record, source, review)
            fields[key] = dict(source_sha256=source, layout=layout, evaluation_state=state,
                               stats_use="inapplicable" if layout == "InheritanceOnly" else "comparison_only",
                               rows=len(ids))
            counts[state] += 1
            if state == "verified":
                matches[key] = review["checked"]
            elif state == "corrected":
                corrections[key] = review
    result = dict(records_sha256=sha256(records), counts=dict(counts), fields=fields,
                  training_evaluation_reviews=matches, display_corrections=corrections,
                  training_complete=not any(counts[k] for k in ("unverified", "comparison_only", "unresolved")))
    return result


def project(plan, package, reviews, selected, runtime):
    """Only the supplier derives the ordered IDs from its pinned lookup and mapping."""
    receipt, records = unpack(package)
    lookup = Path(plan["lookup"]).resolve(strict=True)
    lookup_hash = plan["lookup_sha256"]

    def check_lookup():
        require(lookup_hash == receipt["lookup_sha256"] and
                not any(Path(str(lookup) + suffix).exists() for suffix in ("-wal", "-journal", "-shm")) and
                sha256(lookup.read_bytes()) == lookup_hash, "Lookup changed or differs from package")

    check_lookup()
    with closing(sqlite3.connect(lookup.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        mapping = dependencies(plan, db, lookup_hash)

        def verify_ids(record, ids):
            require(encode(factor_ids(db, mapping, record["factors"])) == encode(ids),
                    "Reviewed factor IDs disagree")

        result = project_fields(receipt, records, reviews, selected, verify_ids)
    check_lookup()
    manifest = dict(schema_version=1, batch=receipt["batch"], package_sha256=sha256(package),
                    records_sha256=sha256(records), lookup_sha256=lookup_hash,
                    lookup_receipt_sha256=plan["lookup_receipt_sha256"], mapping_sha256=plan["mapping_sha256"],
                    runtime_receipts_verified=runtime, selected_factor_ids=selected, fields=result["fields"], reviews=reviews)
    return manifest, result


def pixel_metrics(fields, reviews, reports):
    # Only the validated numeric report is an OCR prediction. A native value or
    # operator-supplied comparison tuple is not a substitute for one.
    checked = {row["source_sha256"]: reviews[key]["checked"] for key, row in fields.items()
               if row["evaluation_state"] in ("verified", "corrected")}
    matches = sum(reports.get(source) == value for source, value in checked.items())
    return dict(pixel_checked=len(checked), exact=matches, missing=len(checked.keys() - reports.keys()),
                at_least_90_percent=matches * 10 >= len(checked) * 9 if checked else None)


def publish_manifest(path, raw):
    """Expose complete bytes only, without replacing an existing certificate."""
    if not path.exists():
        with tempfile.NamedTemporaryFile(dir=path.parent, suffix=".partial", delete=False) as stream:
            stream.write(raw)
            stream.flush()
            os.fsync(stream.fileno())
        staged = Path(stream.name)
        require(staged.read_bytes() == raw, "Incomplete manifest")
        try:
            if os.name == "nt":
                staged.rename(path)  # Windows rename refuses to replace an existing file.
            else:
                os.link(staged, path)
        except FileExistsError:
            pass  # Another writer won. Check its exact bytes below.
        finally:
            staged.unlink(missing_ok=True)
    require(not path.is_symlink() and path.read_bytes() == raw, "Manifest readback mismatch")


def certify(plan, target, package, selected, runtime, reports, *, publish=True):
    require(target.read_bytes() == package, "Package first with the same plan")
    manifest, result = project(plan, package, plan.get("training_reviews", {}), selected, runtime)
    result["ocr_diagnostic"] = pixel_metrics(manifest["fields"], manifest["reviews"], reports)
    raw = encode(manifest)
    digest = sha256(raw)
    path = target.with_name(f"handoff-manifest-{digest}.json")
    if publish:
        publish_manifest(path, raw)
    else:
        require(not path.is_symlink() and path.read_bytes() == raw, "Missing or changed finalized manifest")
    return dict(stage="supplier_checked", manifest=str(path), manifest_sha256=digest, **result)


def check_selection_shape(record, ids):
    """Check import compatibility without deriving or correcting the supplier's IDs."""
    meta = record["metadata"]
    require(meta["region"] == "KR" and meta["format_version"] == "2.0.0", "Unsupported record")
    groups = record["factors"]
    require(isinstance(groups, dict) and set(groups) == {"self", "parent1", "parent2"},
            "Invalid factor groups")
    for rows in groups.values():
        require(isinstance(rows, list) and rows, "Expected nonempty factor group")
        for row in rows:
            require(isinstance(row, dict) and set(row) == {"id", "star"}
                    and type(row["id"]) is int and row["id"] >= 0
                    and type(row["star"]) is int and 1 <= row["star"] <= 3, "Invalid factor row")
    require(isinstance(ids, list) and len(ids) == sum(map(len, groups.values()))
            and all(type(fid) is int and 0 <= fid < 2**63 for fid in ids), "Invalid selected factor IDs")


def check(plan, expected):
    require(nonempty(expected), "Supply the independently approved manifest SHA-256")
    manifest = pinned_json(plan["manifest"], expected, "manifest")
    require(isinstance(manifest, dict) and set(manifest) == {
        "schema_version", "batch", "package_sha256", "records_sha256", "lookup_sha256",
        "lookup_receipt_sha256", "mapping_sha256", "runtime_receipts_verified",
        "selected_factor_ids", "fields", "reviews"
    } and encode(manifest["schema_version"]) == encode(1), "Invalid manifest schema")
    package = Path(plan["archive"]).read_bytes()
    require(sha256(package) == manifest["package_sha256"], "Wrong handoff package")
    receipt, records = unpack(package)
    require(encode(receipt["schema_version"]) == encode(1)
            and receipt["records_sha256"] == manifest["records_sha256"] == plan["records_sha256"],
            "Wrong receiving batch or receipt version")
    entries = receipt["entries"]
    require(isinstance(entries, list) and 1 <= len(entries) <= 128, "Invalid record count")
    sources = [entry["source_sha256"] for entry in entries]
    require(all(re.fullmatch("[a-f0-9]{64}", source) for source in sources)
            and len(set(sources)) == len(entries)
            and sha256(encode(sorted(sources))) == receipt["batch"] == manifest["batch"],
            "Invalid source or batch binding")
    require(receipt["lookup_sha256"] == manifest["lookup_sha256"], "Package lookup mismatch")
    for key in ("lookup_sha256", "lookup_receipt_sha256", "mapping_sha256"):
        pin = manifest[key]
        require(re.fullmatch("[a-f0-9]{64}", pin) and plan.get(key, pin) == pin, f"Invalid or conflicting {key}")

    runtime = manifest["runtime_receipts_verified"]
    required = plan.get("require_runtime", False)
    require(type(required) is bool and (runtime is None or
            (type(runtime) is int and runtime == len(entries) and receipt["provenance"]["mode"] == "installation")),
            "Invalid runtime coverage")
    require(not required or runtime is not None, "Missing runtime coverage")

    selected = manifest["selected_factor_ids"]
    require(isinstance(selected, dict), "Invalid selected records")
    result = project_fields(receipt, records, manifest["reviews"], selected, check_selection_shape)
    require(encode(manifest["fields"]) == encode(result["fields"]), "Manifest field claims disagree")
    return dict(stage="fields_checked", **result)

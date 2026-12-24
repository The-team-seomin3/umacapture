"""Explicit local KR handoff. External operations are recorded, never dispatched."""
import argparse
from contextlib import redirect_stdout
import io
import json
import os
import re
import tempfile
from pathlib import Path
import sqlite3
import sys
import zipfile

from . import fields as verification
from .identity import encode, nonempty, package, require, sha256

# The existing adapter and its sibling imports are script modules.
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "kr_factor_ocr"))
import kr_factor_app as app
import kr_factor_export as exporter


FILES = ("record.json", "prediction.json", "factor.json", "factor.png", "skill.json",
         "skill.png", "campaign.json", "campaign.png", "trainee.jpg")
STAGES = ("packaged", "upload_pending", "uploaded", "delivery_pending", "delivered",
          "evaluator_verified", "inventory_published", "completed")


def read(path):
    return exporter.read_json(path)


def owned_layout(record):
    # Only omission has the legacy Standard meaning. Never infer layout from the numbers.
    layout = record["metadata"].get("record_type", "Standard")
    require(layout in ("Standard", "InheritanceOnly"), "Expected owned Standard or InheritanceOnly")
    return layout


def snapshot(folder):
    app.no_links(folder)
    hashes = {}
    for name in FILES:
        path = folder / name
        app.no_links(path)
        if name == "trainee.jpg" and not path.exists():
            continue
        require(path.is_file() and path.stat().st_size, "Incomplete capture")
        hashes[name] = app.kr.digest(path)
    record = read(folder / "record.json")
    exporter.full_record(record)
    owned_layout(record)
    require(record["metadata"]["format_version"] == "2.0.0", "Unsupported Scout record format")
    return sha256(encode(hashes)), record


def pinned(target):
    pin = target.with_suffix(".sha256")
    app.no_links(target)
    app.no_links(pin)
    raw = target.read_bytes()
    require(sha256(raw) == pin.read_text(encoding="ascii").strip(), "Stored package digest mismatch")
    return raw


def binding_index(plan):
    captures, packages = plan["captures"], plan["packages"]
    require(isinstance(captures, list) and isinstance(packages, list), "Expected explicit capture and package lists")
    folders = []
    for location in captures:
        folder = Path(location)
        require(folder.is_absolute(), "Expected an absolute capture directory")
        source, record = snapshot(folder)
        folders.append((folder, source, owned_layout(record)))
    layouts = {source: layout for _, source, layout in folders}
    matches = {}
    seen = set()
    for item in packages:
        require(isinstance(item, dict) and set(item) == {"path", "sha256"}, "Expected a pinned package")
        path = Path(item["path"])
        require(path.is_absolute(), "Expected an absolute package path")
        app.no_links(path)
        raw = path.read_bytes()
        digest = sha256(raw)
        require(item["sha256"] == digest, "Package digest mismatch")
        if digest in seen:
            continue
        seen.add(digest)
        for source, key, batch, layout in verification.package_bindings(raw):
            if source in layouts:
                require(layouts[source] == layout, "Reviewed record layout does not match source")
                matches.setdefault(source, set()).add((key, batch))
    require(all(snapshot(folder)[0] == source for folder, source, _ in folders), "Capture changed during indexing")
    bindings, conflicts = [], []
    for source, candidates in sorted(matches.items()):
        if len(candidates) != 1:
            conflicts.append(source)
            continue
        key, batch = next(iter(candidates))
        bindings.append(dict(source_sha256=source, capture_key=key, package_batch=batch))
    return dict(schema_version=1, bindings=bindings, conflicts=conflicts)


def existing(state):
    """Read immutable packages, including those awaiting delivery."""
    previous = {}
    for directory in state.iterdir():
        if len(directory.name) != 64:
            continue
        path = directory / "handoff.zip"
        data = pinned(path)
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            receipt = json.loads(z.read("owner-identity-receipt.json"))
            require(receipt["batch"] == path.parent.name, "Misplaced package")
            records = z.read("records.zip")
            require(sha256(records) == receipt["records_sha256"], "Damaged package")
            with zipfile.ZipFile(io.BytesIO(records)) as inner:
                for i, item in enumerate(receipt["entries"], 1):
                    raw = inner.read(f"capture-{i:02}/record-kr.json")
                    require(item["capture_key"] == "sha256:" + sha256(raw), "Invalid record pin")
                    source = item["source_sha256"]
                    require(source not in previous, "Source already packaged twice")
                    numbers = None
                    if owned_layout(json.loads(raw)) == "Standard":
                        numbers = receipt["comparison"]["verified_numbers"].get(sha256(raw))
                    previous[source] = path.parent.name, raw, numbers
    return previous


def discover(active, previous):
    found, skipped = {}, []
    for path in sorted(active.iterdir()):
        if not path.is_dir():
            continue
        try:
            source, record = snapshot(path)
        except (ValueError, KeyError, TypeError, OSError) as exc:
            skipped.append(dict(capture=str(path), reason=str(exc)))
            continue
        require(source not in found, "Duplicate source folders")
        found[source] = dict(capture=str(path), captured_date=record["metadata"]["captured_date"],
                             packaged_in=previous[source][0] if source in previous else None)
    return found, skipped


def session(source, folder, work, config, prepare):
    app.no_links(work)
    command = "run" if prepare and not work.exists() else "load"
    request = app.cli.build_request(config, dict(capture=str(folder), working_dir=str(work)), command)
    if command == "run":
        check = app.cli.preflight(app, request, command, config)
        require(check["status"] == "ok", check["message"])
    with redirect_stdout(sys.stderr):
        result = app.dispatch(command, request)
    require(snapshot(folder)[0] == source, "Source changed during review")
    return request, dict(working_dir=str(work), ready=result["ready_to_export"],
                         review_sha256=result["review_sha256"], issues=result["review_issues"])


def export(request, review_hash, selected):
    """Use the adapter's validator and exporter. Keep the verified bytes in memory."""
    validated = app.dispatch("validate-review", request)
    require(validated["ready_to_export"] and validated["review_sha256"] == review_hash, "Stale review")
    args, _ = app.common_args(request)
    ctx = exporter.load_context(args)
    accepted, rows = exporter.verify_review(ctx, validated["review"])
    raw = exporter.encoded(exporter.derived_record(ctx, accepted))
    ctx.unchanged()
    require(app.kr.digest(args.review) == review_hash, "Review changed")
    selected["sha256:" + sha256(raw)] = [row["factor_id"] for row in rows]
    return raw


def compare(exports, history, numeric):
    # Never coalesce a repeat on a heuristic. Keep exact file duplicates out.
    seen, identities, factors, scores = set(), set(), {}, {}
    potential = {}
    for source, raw in [(None, raw) for raw in history] + sorted(exports.items()):
        record = json.loads(raw)
        meta = record["metadata"]
        identity = meta["record_id"]["self"], meta["captured_date"]
        digest = sha256(raw)
        if source:
            require(digest not in seen and identity not in identities, "Previously exported record or identity")
        seen.add(digest)
        identities.add(identity)
        signature = sha256(encode(record["factors"]))
        checks = [(factors, signature, "ordered_factors")]
        numbers = None
        if owned_layout(record) == "Standard":
            numbers = numeric.get(digest)
            if numbers is None:
                stats = record["status"]
                numbers = [record["evaluation_value"], *(stats[k] for k in
                           ("speed", "stamina", "power", "guts", "intelligence"))]
            require(isinstance(numbers, list) and len(numbers) == 6 and all(type(n) is int for n in numbers),
                    "Invalid comparison values")
            checks.append((scores, tuple(numbers), "score_and_stats"))
        peers = {}
        for index, value, reason in checks:
            matches = index.setdefault(value, set())
            if source:
                for peer in matches:
                    peers.setdefault(peer, []).append(reason)
            matches.add(digest)
        if peers:
            potential[source] = dict(record_sha256=digest, matches=peers, numbers=numbers)
    return potential


def events(directory, digest):
    current = "packaged"
    for expected in STAGES[1:]:
        path = directory / (expected + ".json")
        app.no_links(path)
        if path.exists():
            event = read(path)
            require(STAGES.index(expected) == STAGES.index(current) + 1 and event["sha256"] == digest
                    and event["stage"] == expected and nonempty(event["evidence"]), "Broken ledger")
            current = expected
    return current


def ledger_snapshot(directory):
    target = directory / "handoff.zip"
    app.no_links(target)
    digest = sha256(pinned(target))
    stage = events(directory, digest)
    upload = (directory / "upload_pending.json").read_bytes() if stage != "packaged" else None
    return digest, stage, upload


def status(directory, args, delivery=None, *, snapshot=None):
    target = directory / "handoff.zip"
    current = ledger_snapshot(directory)
    require(snapshot is None or current == snapshot, "Ledger changed, reload")
    digest, stage, _ = current
    if args.command == "record":
        require(args.sha256 == digest and nonempty(args.evidence), "Need matching ZIP hash and evidence")
        require(STAGES.index(args.stage) == STAGES.index(stage) + 1, "Unexpected milestone")
        stage = args.stage
        event = dict(stage=stage, sha256=digest, evidence=args.evidence)
        if delivery is not None:
            event["delivery"] = delivery
        event = encode(event)
        # Never expose a partial event. Publish only if no other writer won.
        with tempfile.NamedTemporaryFile(dir=directory, suffix=".partial", delete=False) as stream:
            stream.write(event)
            stream.flush()
            os.fsync(stream.fileno())
        staged = Path(stream.name)
        require(staged.read_bytes() == event, "Incomplete event")
        destination = directory / (stage + ".json")
        require(ledger_snapshot(directory) == current, "Ledger changed, reload")
        if os.name == "nt":
            # Windows rename fails when the destination exists. POSIX rename overwrites.
            staged.rename(destination)
        else:
            os.link(staged, destination)
            staged.unlink()
        require(events(directory, digest) == stage, "Ledger readback failed")
    return dict(batch=directory.name, stage=stage, archive=str(target), sha256=digest)

def delivery_mode(plan):
    mode = plan.get("delivery_mode", "certified")
    require(mode in ("certified", "factor_identity_only"), "Unexpected delivery mode")
    if mode == "factor_identity_only":
        require(nonempty(plan.get("factor_identity_only_reason")), "Need explicit limited-delivery reason")
    return mode


def finalize_package(plan, target, data, selected, runtime, predictions, *, validate_only=False):
    supplier = verification.certify(plan, target, data, selected, runtime, predictions,
                                    publish=not validate_only)
    require(supplier["stage"] == "supplier_checked", "Supplier certification failed")
    require(not supplier["counts"].get("unverified"), "Missing explicit Standard training declaration")
    receipt, records = verification.unpack(data)
    required = plan.get("require_runtime", False)
    require(type(required) is bool, "Invalid runtime requirement")
    receiving = dict(archive=str(target), manifest=supplier["manifest"], records_sha256=sha256(records),
                     require_runtime=required or runtime is not None)
    receiver = verification.check(receiving, supplier["manifest_sha256"])
    require(receiver["stage"] == "fields_checked" and
            all(encode(receiver[key]) == encode(supplier[key]) for key in receiver if key != "stage"),
            "Supplier and receiver field claims differ")
    evidence = dict(schema_version=1, batch=receipt["batch"], package_sha256=sha256(data),
                    manifest_sha256=supplier["manifest_sha256"], runtime_receipts_verified=runtime,
                    runtime_pins_sha256=sha256(encode(plan.get("runtime_receipts"))),
                    receiver=receiver)
    raw = encode(evidence)
    digest = sha256(raw)
    path = target.with_name(f"handoff-finalization-{digest}.json")
    app.no_links(path)
    if validate_only:
        require(path.is_file() and path.read_bytes() == raw, "Missing or changed finalization receipt")
    else:
        verification.publish_manifest(path, raw)
    return dict(stage="handoff_ready", delivery_mode="certified", batch=receipt["batch"],
                archive=str(target), sha256=sha256(data), manifest=supplier["manifest"],
                manifest_sha256=supplier["manifest_sha256"], records_sha256=sha256(records),
                finalization=str(path), finalization_sha256=digest,
                runtime_receipts_verified=runtime, records=len(receipt["entries"]),
                identities=len(receipt["entries"]), ordered_rows=sum(field["rows"] for field in receiver["fields"].values()),
                receiver=receiver, counts=receiver["counts"], training_complete=receiver["training_complete"],
                ocr_diagnostic=supplier["ocr_diagnostic"])


def delivery_gate(plan, directory, args, snapshot):
    """Bind a new intent to ready bytes; preserve pre-existing legacy ledger events."""
    target = directory / "handoff.zip"
    digest, stage, upload = snapshot
    recorded = json.loads(upload).get("delivery") if upload is not None else None
    new_intent = args.command == "record" and args.stage == "upload_pending"
    pending = stage in ("upload_pending", "delivery_pending")
    next_intent = args.command == "record" and args.stage == "delivery_pending"
    if not new_intent and not ((pending or next_intent) and recorded is not None):
        return None
    mode = delivery_mode(plan)
    if mode == "factor_identity_only":
        delivery = dict(mode=mode, reason=plan["factor_identity_only_reason"])
    else:
        check_args = argparse.Namespace(command="finalize", plan=args.plan, validate_only=True)
        ready = execute(check_args, plan=plan)
        require(ready["stage"] == "handoff_ready", "Certified delivery requires current finalization")
        require(ready["batch"] == directory.name and ready["sha256"] == digest
                and Path(ready["archive"]) == target, "Finalization belongs to another package")
        delivery = dict(mode=mode, manifest_sha256=ready["manifest_sha256"],
                        finalization_sha256=ready["finalization_sha256"])
    require(recorded is None or encode(recorded) == encode(delivery), "Delivery intent changed")
    return delivery if new_intent else None


def native_record_digest(directory, pin, current):
    """Validate the one allowed transition, never normalize later edits to the admitted file."""
    receipt = directory / "recognition-provenance.json"
    members = set(directory.iterdir())
    if "admission_sha256" not in pin:
        require(members == {receipt}, "Unexpected or interrupted recognition evidence")
        return app.kr.digest(current)

    original = directory / "native-record.json"
    admission = directory / "admission.json"
    require(members == {receipt, original, admission}, "Incomplete or regenerated admission evidence")
    for path in (original, admission):
        app.no_links(path)
        require(path.is_file(), "Missing admission evidence")
    expected = dict(schema_version=1, receipt_sha256=pin["sha256"], admitted_sha256=app.kr.digest(current))
    require(app.kr.digest(admission) == pin["admission_sha256"] and encode(read(admission)) == encode(expected),
            "Admission pin or persisted record mismatch")

    native_hash = app.kr.digest(original)
    before, after = read(original), read(current)
    exporter.full_record(before)
    exporter.full_record(after)
    old, new = before["metadata"], after["metadata"]
    parents = ("parent1", "parent2")
    require(all(old["record_id"].get(k) is None for k in parents)
            and old.get("relation_bonus") is None
            and any(nonempty(new["record_id"].get(k)) for k in parents),
            "Expected initial parent assignment")
    for metadata in (old, new):
        for key in parents:
            metadata["record_id"].pop(key, None)
        metadata.pop("relation_bonus", None)
    require(encode(before) == encode(after) and native_hash == app.kr.digest(original)
            and app.kr.digest(current) == expected["admitted_sha256"],
            "Admission changed non-inheritance data")
    return native_hash


def verify_runtime(plan, requests):
    """Additional local gate. Never treat a receipt as permission to skip installation evidence."""
    if "runtime_receipts" not in plan:
        return {}
    check = plan["runtime_receipts"]
    proof = plan["provenance"]
    require(proof["mode"] == "installation", "Runtime evidence requires the registered installation")
    root = Path(check["root"])
    pins = check["pins"]
    require(root.is_absolute() and isinstance(pins, dict) and set(pins) == set(requests),
            "Expected exact runtime receipt coverage")
    for source, request in requests.items():
        folder = Path(request["capture"])
        meta = read(folder / "record.json")["metadata"]
        record_id = meta["record_id"]["self"]
        require(folder.name == record_id, "Unexpected original capture directory")
        directory = root / record_id
        path = directory / "recognition-provenance.json"
        app.no_links(path)
        require(path.is_file(), "Missing recognition evidence")
        pin = pins[source]
        require(app.kr.digest(path) == pin["sha256"], "Receipt digest mismatch")
        receipt = read(path)
        generation = pin["generation"]
        require(isinstance(generation, str) and re.fullmatch(
            r"[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}", generation),
            "Invalid recognition generation")
        expected = dict(schema_version=1, generation=generation, region=meta["region"],
                        recognizer_version=meta["recognizer_version"], record_id=record_id,
                        character_onnx_sha256=proof["baseline_model"], ordered_mapping_sha256=proof["baseline_list"],
                        record_sha256=native_record_digest(directory, pin, folder / "record.json"),
                        prediction_sha256=app.kr.digest(folder / "prediction.json"),
                        factor_png_sha256=app.kr.digest(folder / "factor.png"))
        require(encode(receipt) == encode(expected) and app.kr.digest(path) == pin["sha256"],
                "Runtime evidence conflicts with original capture or registered pair")
    return {"runtime_receipts_verified": len(requests)}


def execute(args, *, plan=None):
    if plan is None:
        plan = read(args.plan)
    if args.command == "binding-index":
        return binding_index(plan)
    if args.command == "check-fields":
        return verification.check(plan, args.sha256)
    state = Path(plan["state"])
    require(state.is_absolute() and state.is_dir(), "Create a private state directory first")
    app.no_links(state)
    state = state.resolve()
    active = Path(plan["active"]).resolve(strict=True)
    require(active != state and not active.is_relative_to(state) and not state.is_relative_to(active),
            "Keep state outside active storage")
    command = args.command
    sources = plan.get("sources", [])
    require(isinstance(sources, list) and len(sources) == len(set(sources)), "Duplicate sources")
    batch = sha256(encode(sorted(sources)))
    directory = state / batch
    target = directory / "handoff.zip"
    app.no_links(target)
    if command in ("record", "status"):
        ledger = ledger_snapshot(directory)
        delivery = delivery_gate(plan, directory, args, ledger)
        return status(directory, args, delivery, snapshot=ledger)
    previous = existing(state)
    found, skipped = discover(active, previous)
    if command == "discover":
        return dict(captures=found, skipped=skipped)
    require(1 <= len(sources) <= 128 and set(sources) <= found.keys(), "Missing or changed selection")
    require(all(found[k]["packaged_in"] in (None, batch) for k in sources), "Already packaged elsewhere")
    config = read(Path(plan["config"]))
    sessions, requests = {}, {}
    adopted = plan.get("existing_reviews", {})
    for source in sorted(sources):
        folder = Path(found[source]["capture"])
        work = state / ("review-" + source)
        if source in adopted:
            work = Path(adopted[source])
            require(work.is_absolute() and work.is_dir(), "Existing review missing")
        start = command in ("run", "prepare") and not target.exists() and source not in adopted
        requests[source], sessions[source] = session(source, folder, work, config, start)
    result = dict(batch=batch, sessions=sessions)
    if not all(s["ready"] for s in sessions.values()):
        return dict(result, stage="review_pending")
    if command in ("review-status", "prepare"):
        return dict(result, stage="reviewed")
    selected = {}
    exports = {k: export(req, sessions[k]["review_sha256"], selected) for k, req in requests.items()}
    result["record_sha256"] = {k: sha256(raw) for k, raw in exports.items()}
    if "observations" not in plan:
        return dict(result, stage="identity_pending")
    history = [Path(p).read_bytes() for p in plan.get("prior_exports", [])]
    numeric = dict(plan.get("verified_numbers", {}))
    for prior, raw, numbers in previous.values():
        if prior != batch:
            history.append(raw)
            if numbers is not None:
                digest = sha256(raw)
                require(numeric.setdefault(digest, numbers) == numbers, "Conflicting historical numbers")
    # Exclude placeholders before reading reports or attesting verified numbers in the receipt.
    inheritance = {k for k, raw in exports.items() if owned_layout(json.loads(raw)) == "InheritanceOnly"}
    for source in inheritance:
        numeric.pop(result["record_sha256"][source], None)
    predictions = {}
    for source, report in plan.get("numeric_reports", {}).items():
        if source in inheritance:
            continue
        folder = Path(found[source]["capture"])
        raw = Path(report["path"]).read_bytes()
        require(sha256(raw) == report["sha256"], "Numeric report digest mismatch")
        review = json.loads(raw)
        require(type(review["complete"]) is bool and all(
            review["inputs_sha256"][name] == app.kr.digest(folder / name)
            for name in ("record.json", "prediction.json", "skill.png")), "Unbound numeric report")
        if not review["complete"]:
            continue  # Partial reports supply no score/stat comparison attestation.
        fields = [review["fields"][n] for n in
                  ("evaluation_value", "speed", "stamina", "power", "guts", "intelligence")]
        require(all(f["status"] == "resolved" for f in fields), "Incomplete numeric fields")
        numeric[sha256(exports[source])] = [f["value"] for f in fields]
        predictions[source] = fields[0]["value"]
    suspects = compare(exports, history, numeric)
    decisions = plan.get("repeat_review", {})
    if any(not isinstance(decisions.get(k), dict) or not nonempty(decisions[k].get("basis"))
           or encode(decisions[k].get("comparison")) != encode(match) for k, match in suspects.items()):
        return dict(result, stage="repeat_review_pending", possible_repeats=suspects)
    comparison = dict(repeat_review={k: decisions[k] for k in suspects}, verified_numbers={
        digest: numeric[digest] for digest in result["record_sha256"].values() if digest in numeric})
    comparison["review_sha256"] = {k: v["review_sha256"] for k, v in sessions.items()}
    data = package(plan, batch, exports, comparison)
    for k, request in requests.items():
        require(snapshot(Path(request["capture"]))[0] == k and
                app.kr.digest(Path(request["working_dir"]) / "review.json") == sessions[k]["review_sha256"],
                "Capture or review changed")
    runtime = verify_runtime(plan, requests)
    if target.exists():
        require(target.read_bytes() == data, "Existing package differs, preserve it")
    if command == "certify":
        return verification.certify(plan, target, data, selected, runtime.get("runtime_receipts_verified"),
                                    predictions)
    if command == "verify":
        return dict(result, stage="verified", sha256=sha256(data), **runtime)
    if command == "finalize":
        require(target.is_file(), "Package first with the same plan")
    # One writer across batches. A concurrent delivery cannot reuse a selected source.
    with exporter.output_lock(state / "publish"):
        require(existing(state) == previous, "Ledger changed, reload")
        verify_runtime(plan, requests)
        if not target.exists():
            staging = state / (batch + ".partial")
            staging.mkdir()
            temp = staging / "handoff.zip"
            with temp.open("xb") as stream:
                stream.write(data)
            require(temp.read_bytes() == data, "Staging failed")
            temp.with_suffix(".sha256").write_text(sha256(data), encoding="ascii")
            staging.rename(directory)
        require(target.read_bytes() == data, "Package readback failed")
        if command in ("run", "finalize"):
            mode = delivery_mode(plan)
            if mode == "certified":
                return dict(finalize_package(plan, target, data, selected, runtime.get("runtime_receipts_verified"),
                                             predictions, validate_only=getattr(args, "validate_only", False)),
                            ledger_stage=events(directory, sha256(data)))
            require(not getattr(args, "validate_only", False), "Certified delivery requires certified finalization")
            return dict(status(directory, args), **runtime, stage="factor_identity_ready",
                        delivery_mode=mode, ledger_stage=events(directory, sha256(data)), omitted_display_evidence=plan["factor_identity_only_reason"])
    return dict(status(directory, args), **runtime)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("discover", "prepare", "review-status", "verify",
                                            "package", "run", "status", "record", "certify", "check-fields", "finalize", "binding-index"))
    parser.add_argument("--plan", required=True, type=Path)
    parser.add_argument("--stage", choices=STAGES[1:])
    parser.add_argument("--sha256")
    parser.add_argument("--evidence")
    args = parser.parse_args(argv)
    try:
        if args.command == "record":
            require(args.stage is not None, "Missing stage")
        result = execute(args)
    except (ValueError, TypeError, KeyError, OSError, RuntimeError, AttributeError, sqlite3.Error, zipfile.BadZipFile) as exc:
        reason = (type(exc).__name__ if args.command == "binding-index" and isinstance(exc, OSError)
                  else str(exc))
        print(json.dumps(dict(stage="error", reason=reason)))
        return 1
    print(json.dumps(result))
    return 2 if result.get("stage", "").endswith("_pending") else 0


if __name__ == "__main__":
    sys.exit(main())

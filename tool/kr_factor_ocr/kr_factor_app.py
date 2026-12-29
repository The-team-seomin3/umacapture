# /// script
# requires-python = ">=3.12"
# dependencies = ["rapidocr==3.10.0", "onnxruntime==1.31.1", "opencv-python-headless==4.13.0.92", "numpy==2.5.4"]
# ///
"""JSON process boundary for the Korean factor review application. See APP_PROTOCOL.md."""
from __future__ import annotations

import argparse
from collections import Counter
from contextlib import redirect_stdout
import json
import os
import shutil
import unicodedata
from pathlib import Path
import sys
import tempfile

sys.dont_write_bytecode = True
import kr_factor_cli as cli
import kr_factor_export as exporter
import kr_factor_ocr as kr

SCHEMA_VERSION = 1
OPERATIONS = ("run", "load", "lookup", "save-review", "validate-review", "export", "review-diff")
COMMANDS = (*OPERATIONS, "preflight")
EDITABLE_ROW = {"decision", "observed_name", "master_name", "star", "app_sid", "factor_id",
                "factor_group_id", "name_difference_reason", "evidence"}
LIMITATIONS = [
    "Candidates are unverified; every row needs independent pixel review or explicit confirmation.",
    "Confirm full capture coverage, group boundaries, and no missing or duplicate rows.",
    "Only factors are recognized in Korean; copied non-factor values remain unverified.",
    "The original Japanese record and recognition path are preserved.",
]


def absolute_path(request, key):
    value = request.get(key)
    if not isinstance(value, str) or not value.strip() or not Path(value).is_absolute():
        raise ValueError(f"{key} must be an explicit absolute local path")
    return Path(value).resolve()


def no_links(path):
    # Writes must not follow a redirected file/directory into another input/run.
    for part in (path, *path.parents):
        if part.is_symlink() or (hasattr(part, "is_junction") and part.is_junction()):
            raise ValueError("Writable paths must not contain symbolic links or junctions")


def pinned_hash(request, key):
    value = request.get(key)
    if not isinstance(value, str) or len(value) != 64 or any(c not in "0123456789abcdefABCDEF" for c in value):
        raise ValueError(f"{key} must be a SHA256 hex string")
    return value.lower()


def common_args(request):
    paths = {key: absolute_path(request, key) for key in
             ("capture", "master", "factor_info", "module_version", "model", "working_dir")}
    # Check the original spelling as well as the resolved writable path.
    no_links(Path(request["working_dir"]))
    work = paths.pop("working_dir")
    protected = [paths["capture"], *(paths[key].parent for key in
                  ("master", "factor_info", "module_version", "model"))]
    if any(work == p or p in work.parents or work in p.parents for p in protected):
        raise ValueError("working_dir must be separate from capture/master/module/model inputs")
    if kr.digest(paths["model"]) != kr.MODEL_SHA256:
        raise ValueError("Model differs from the pinned Korean PP-OCRv5 artifact")
    args = argparse.Namespace(**paths, master_sha256=pinned_hash(request, "master_sha256"),
                              factor_info_sha256=pinned_hash(request, "factor_info_sha256"),
                              diagnostics=work / "diagnostics", review=work / "review.json")
    no_links(args.diagnostics)
    no_links(args.review)
    return args, work


class WorkDirectoryExists(FileExistsError):
    pass


class StaleReviewTools(ValueError):
    pass


def review_issues(ctx, review):
    """Reject corrupt drafts; return missing confirmations without inventing any."""
    template = exporter.review_template(ctx)
    if type(review) is not dict or (set(review) | {"owner_handoff"}) != set(template):
        raise ValueError("Review fields differ from the prepared template")
    for key in ("review_version", "bindings"):
        if exporter.canonical(review[key]) != exporter.canonical(template[key]):
            if key == "bindings" and isinstance(review[key], dict) and (
                review[key].get("tool_sha256") != template[key]["tool_sha256"]
            ):
                raise StaleReviewTools("Stale review tool bindings; preserve the draft and prepare a fresh review")
            raise ValueError("Review bindings are immutable; reload this capture")
    if not isinstance(review["reviewer"], str):
        raise ValueError("Reviewer must be text")
    coverage = review["coverage"]
    if type(coverage) is not dict or set(coverage) != set(template["coverage"]):
        raise ValueError("Coverage fields differ from the prepared template")
    if any(type(coverage[key]) is not bool for key in exporter.COVERAGE):
        raise ValueError("Coverage confirmations must be booleans")
    if not isinstance(coverage["evidence"], str):
        raise ValueError("Coverage evidence must be text")
    rows = review["rows"]
    if type(rows) is not list or len(rows) != len(template["rows"]):
        raise ValueError("Review has missing or extra rows")
    issues = exporter.owner_handoff_issues(ctx, review)
    if not review["reviewer"].strip():
        issues.append("Provide reviewer attribution")
    for key in exporter.COVERAGE:
        if not coverage[key]:
            issues.append(f"Confirm capture coverage: {key}")
    if not coverage["evidence"].strip():
        issues.append("Provide capture coverage evidence")
    for row, source in zip(rows, template["rows"]):
        if type(row) is not dict or set(row) != set(source):
            raise ValueError("Review row fields differ from the prepared template")
        for key in set(source) - EDITABLE_ROW:
            if exporter.canonical(row[key]) != exporter.canonical(source[key]):
                raise ValueError("Review row/crop/order and original observations are immutable")
        if row["decision"] not in ("unreviewed", "verified", "confirmed"):
            raise ValueError("Unsupported row decision")
        for key in ("observed_name", "master_name", "name_difference_reason", "evidence"):
            if row[key] is not None and not isinstance(row[key], str):
                raise ValueError("Draft row text must be text or null")
        for key in ("star", "app_sid", "factor_id", "factor_group_id"):
            if row[key] is not None:
                kr.integer(row[key])
        if row["star"] is not None and not 1 <= row["star"] <= 3:
            raise ValueError("Draft stars must be 1 through 3")
        if row["decision"] == "unreviewed":
            issues.append(f"Review {row['group']}/{row['index']}")
            continue
        # Drafts may be partial, but an explicitly selected identity must be real.
        for key in ("observed_name", "master_name", "evidence"):
            exporter.text(row[key])
        if row["observed_name"] != row["master_name"]:
            exporter.text(row["name_difference_reason"])
        sid, star = kr.integer(row["app_sid"]), kr.integer(row["star"], 1)
        fid, group = kr.integer(row["factor_id"]), kr.integer(row["factor_group_id"])
        actual = ctx.factors.get(fid)
        if star > 3 or actual is None or (actual["factor_group_id"], actual["stars"], actual["name_ko"]) != (
                group, star, row["master_name"]):
            raise ValueError("Selected master name/star/ID chain is invalid")
        if ctx.resolver.sids.get(group) != [sid]:
            raise ValueError("Selected module SID is missing or ambiguous")
    if not issues:
        # The existing exporter remains authoritative for a completed review.
        exporter.verify_review(ctx, review)
    return issues


def session(ctx, args, work, review=None):
    review_hash = kr.digest(args.review)
    review = exporter.read_json(args.review) if review is None else review
    if kr.digest(args.review) != review_hash:
        raise ValueError("Review changed during read; reload")
    issues = review_issues(ctx, review)
    rows = []
    for row in ctx.rows:
        rows.append({**row, "verified": False,
                     "name_crop": str(args.diagnostics / f"crops/{row['group']}-{row['index']:03d}-name.png"),
                     "star_crop": str(args.diagnostics / f"crops/{row['group']}-{row['index']:03d}-star.png")})
    ctx.unchanged()
    if kr.digest(args.review) != review_hash:
        raise ValueError("Review changed during validation; reload")
    return {"status": "needs_review" if issues else "ok", "completed": False,
            "working_dir": str(work), "diagnostics": str(args.diagnostics), "review_path": str(args.review),
            "review_sha256": review_hash, "source_image": str(args.capture / "factor.png"),
            "rows": rows, "review": review, "review_issues": issues, "ready_to_export": not issues,
            "limitations": LIMITATIONS}


def preserve_owner_requests(previous, updated):
    def requests(review):
        return review.get("owner_handoff", {}).get("requests", [])

    current = {(r["group"], r["index"]): r for r in requests(updated)}
    for old in requests(previous):
        new = current.get((old["group"], old["index"]))
        if new is None or any(new[k] != old[k] for k in ("question", "reason")):
            raise ValueError("Preserve saved owner questions and reasons")
        if old["answer"] is not None and new["answer"] != old["answer"]:
            raise ValueError("Preserve the saved owner answer")


def save_review(ctx, args, work, request):
    review = request.get("review")
    review_issues(ctx, review)
    expected = pinned_hash(request, "expected_review_sha256")
    staged = None
    with exporter.output_lock(args.review):
        if kr.digest(args.review) != expected:
            raise ValueError("Review draft changed; reload before saving")
        previous = exporter.read_json(args.review)
        review_issues(ctx, previous)
        preserve_owner_requests(previous, review)
        try:
            fd, name = tempfile.mkstemp(prefix=".review-stage-", suffix=".json", dir=work)
            staged = Path(name)
            with os.fdopen(fd, "wb") as stream:
                stream.write(exporter.encoded(review))
                stream.flush()
                os.fsync(stream.fileno())
            if exporter.canonical(exporter.read_json(staged)) != exporter.canonical(review):
                raise ValueError("Staged review read-back failed")
            ctx.unchanged()
            if kr.digest(args.review) != expected:
                raise ValueError("Review draft changed during save")
            os.replace(staged, args.review)
            staged = None
        finally:
            if staged is not None:
                staged.unlink(missing_ok=True)
    return session(ctx, args, work)


def lookup(request):
    master, module = absolute_path(request, "master"), absolute_path(request, "factor_info")
    if kr.digest(module) != pinned_hash(request, "factor_info_sha256"):
        raise ValueError("Module factor metadata pin mismatch")
    factors, _ = kr.load_master(master, pinned_hash(request, "master_sha256"))
    resolver = kr.Resolver(factors, exporter.read_json(module))
    query = request.get("query", "")
    if not isinstance(query, str):
        raise ValueError("query must be text")
    star = request.get("star")
    if star is not None and (type(star) is not int or not 1 <= star <= 3):
        raise ValueError("star must be 1 through 3")
    offset, limit = request.get("offset", 0), request.get("limit", 50)
    if type(offset) is not int or offset < 0 or type(limit) is not int or not 1 <= limit <= 200:
        raise ValueError("Invalid lookup offset/limit")
    browse = not kr.normalize(query)
    query = kr.lookup_key(query)
    matches = []
    for f in factors:
        if star is not None and f["stars"] != star:
            continue
        if not browse and (not query or query not in kr.lookup_key(f["name_ko"])):
            continue
        sids = resolver.sids.get(f["factor_group_id"], [])
        matches.append({"name_ko": f["name_ko"], "factor_id": f["factor_id"],
                        "factor_group_id": f["factor_group_id"], "star": f["stars"],
                        "app_sids": sids, "selectable": len(sids) == 1})
    if kr.digest(module) != pinned_hash(request, "factor_info_sha256"):
        raise ValueError("Module factor metadata changed during lookup")
    return {"status": "ok", "completed": False, "matches": matches[offset:offset + limit],
            "total": len(matches), "offset": offset, "limit": limit}


# Historical v1 producer/exporter pairs from the verified #32 handoff.
# A matching pair alone is insufficient: the operator must pin the archived review.
LEGACY_EXPORTER = "6473cd856c806852fc21b0a5accd7d59aeedef2c052d2e87179a0d578435681a"
LEGACY_PRODUCERS = {
    "b9ca70879a6cfe05accf3ae546f075889a741516a27d837f85f71cdf2f46bf79": False,
    "b92c12e3d1bdea60c0d270ae893f8a899b9b8ce7279ff037f2168b8d50ef3ac4": True,
}


def legacy_retry(row, retry, ctx):
    """Project only an authenticated, uniquely selectable historical offer."""
    if row["candidates"] or type(retry) is not dict:
        raise ValueError("Invalid legacy retry source")
    expected = {"method": "bicubic_2x", "attempted": True, "verified": False, "completed": False}
    if any(exporter.canonical(retry.get(k)) != exporter.canonical(v) for k, v in expected.items()):
        raise ValueError("Invalid legacy retry evidence")
    if retry.get("status") == "error":
        if (set(retry) != set(expected) | {"status", "error_type", "message"}
                or not isinstance(retry["error_type"], str) or not isinstance(retry["message"], str)):
            raise ValueError("Invalid legacy retry failure")
        return
    if set(retry) != set(expected) | {"status", "raw_text", "score", "candidates", "candidate_status"}:
        raise ValueError("Invalid legacy retry fields")
    if (not isinstance(retry.get("raw_text"), str) or type(retry.get("score")) not in (int, float)
            or not 0 <= retry["score"] <= 1):
        raise ValueError("Invalid legacy retry reading")
    observed = {"star": row["star"], "candidates": retry["candidates"], "status": retry["candidate_status"]}
    candidates = exporter.original_recommendation(observed, ctx.factors, ctx.resolver, 1)["candidates"]
    if retry["status"] != ("candidates" if candidates else "empty"):
        raise ValueError("Inconsistent legacy retry status")
    if len(candidates) == 1 and len(candidates[0]["app_sids"]) == 1:
        row["retry"] = {"status": "suggestion", "candidate": candidates[0]}


def legacy_session(args, pin):
    """Validate archived v1 inputs in isolation, never changing a saved binding."""
    if kr.digest(args.review) != pin:
        raise ValueError("Archived review pin mismatch")
    review = exporter.read_json(args.review)
    bindings = review["bindings"]
    tools = bindings["tool_sha256"]
    producer = tools["kr_factor_ocr.py"]
    if producer not in LEGACY_PRODUCERS or tools["kr_factor_export.py"] != LEGACY_EXPORTER:
        raise ValueError("Unsupported legacy tool pair")
    path = args.diagnostics / "diagnostic.json"
    no_links(path)
    diagnostic_hash = kr.digest(path)
    if bindings["diagnostic_sha256"] != diagnostic_hash:
        raise ValueError("Archived diagnostic pin mismatch")
    diagnostic = exporter.read_json(path)
    if type(diagnostic["diagnostic_version"]) is not int or diagnostic["diagnostic_version"] != 1:
        raise ValueError("Expected an archived v1 diagnostic")
    retries = {}
    for i, row in enumerate(diagnostic["rows"]):
        if "retry" in row:
            if not LEGACY_PRODUCERS[producer]:
                raise ValueError("Unexpected historical retry")
            retries[i] = row.pop("retry")
    summary = diagnostic.get("retry_summary")
    if retries or summary is not None:
        if not LEGACY_PRODUCERS[producer] or type(summary) is not dict:
            raise ValueError("Missing or unexpected legacy retry summary")
        totals = {"enabled": True, "method": "bicubic_2x", "attempted_rows": len(retries),
                  "rows_with_candidates": sum(r["status"] == "candidates" for r in retries.values()),
                  "error_rows": sum(r["status"] == "error" for r in retries.values()), "verified_rows": 0}
        if any(exporter.canonical(summary.get(k)) != exporter.canonical(v) for k, v in totals.items()):
            raise ValueError("Legacy retry summary mismatch")
    # The live reader rejects v1 retries. Isolate its source/crop validation
    # from the historical retry shape; check that shape separately below.
    with tempfile.TemporaryDirectory(prefix="umacapture-legacy-diff-") as tmp:
        projected = Path(tmp)
        (projected / "crops").mkdir()
        (projected / "diagnostic.json").write_bytes(exporter.encoded(diagnostic))
        for row in diagnostic["rows"]:
            group, index = row["group"], kr.integer(row["index"], 1)
            if group not in kr.GROUPS:
                raise ValueError("Invalid historical group")
            for label in ("name", "star"):
                relative = f"crops/{group}-{index:03d}-{label}.png"
                source = args.diagnostics / relative
                no_links(source)
                shutil.copyfile(source, projected / relative)
        ctx = exporter.load_context(argparse.Namespace(**{**vars(args), "diagnostics": projected}))
        expected = {**ctx.bindings, "diagnostic_sha256": diagnostic_hash,
                    "tool_sha256": {"kr_factor_ocr.py": producer, "kr_factor_export.py": LEGACY_EXPORTER}}
        if exporter.canonical(bindings) != exporter.canonical(expected):
            raise ValueError("Archived review bindings differ from verified inputs")
        review_issues(ctx, {**review, "bindings": ctx.bindings})
        for i, retry in retries.items():
            legacy_retry(ctx.rows[i], retry, ctx)
        # Recheck the original files at the end of the whole batch.
        ctx.paths["diagnostic"] = path
        ctx.hashes["diagnostic"] = diagnostic_hash
        for key in ctx.paths:
            if key.startswith("crops/"):
                ctx.paths[key] = args.diagnostics / key
        ctx.unchanged()
    return ctx, {"review": review, "review_sha256": pin, "ready_to_export": False}


def normalized_name(text):
    return "".join(unicodedata.normalize("NFC", text).replace("・", "·").split()).casefold()


def classify_name(counts, raw, observed):
    original, final = normalized_name(raw), normalized_name(observed)
    if original == final:
        counts["normalized_only"] += raw != observed
        return
    counts["persistent"] += 1
    marks = ("○", "◎")
    if final.endswith(marks) and not original.endswith(final[-1]):
        counts[final[-1]] += 1
        if original.endswith(marks) or (original.startswith(final[:-1]) and original != final[:-1]):
            counts["circle_substituted"] += 1
        else:
            counts["circle_missing"] += 1
    elif original.endswith(marks) and not final.endswith(marks):
        counts["circle_extra"] += 1
        counts[original[-1]] += 1


def review_differences(request):
    """Summarize saved decisions without preparing, saving or exporting a review."""
    requests = request.get("reviews", [request])
    if not isinstance(requests, list) or not requests:
        raise ValueError("Expected a nonempty reviews list")
    if "reviews" in request and set(request) - {"schema_version", "reviews"}:
        raise ValueError("Use individual session inputs inside reviews")
    sources, sessions = set(), []
    snapshots = []
    for entry in requests:
        args, work = common_args(cli.build_request({}, entry, "review-diff"))
        if "legacy_review_sha256" in entry:
            ctx, saved = legacy_session(args, pinned_hash(entry, "legacy_review_sha256"))
        else:
            ctx = exporter.load_context(args)
            saved = session(ctx, args, work)
        source = tuple(ctx.hashes[name] for name in ("record.json", "prediction.json", "factor.json", "factor.png"))
        if source in sources:
            raise ValueError("Duplicate source capture in review aggregate")
        sources.add(source)
        if snapshots and ctx.bindings["master_sha256"] != snapshots[0][0].bindings["master_sha256"]:
            raise ValueError("Use one pinned master per review aggregate")
        snapshots.append((ctx, args.review, saved["review_sha256"]))
        sessions.append((ctx.rows, saved, "legacy_review_sha256" in entry))
    result = summarize_reviews(sessions)
    for ctx, path, digest in snapshots:
        ctx.unchanged()
        if kr.digest(path) != digest:
            raise ValueError("Review changed during aggregation")

    return result


def summarize_reviews(sessions):
    """Project validated observations and decisions into the #29 row metrics."""
    counts, changes = Counter(), Counter()
    for rows, saved, legacy in sessions:
        counts["legacy_sessions"] += legacy
        review = saved["review"]
        counts["ready_sessions"] += saved["ready_to_export"]
        pending = {(r["group"], r["index"]) for r in review.get("owner_handoff", {}).get("requests", [])
                   if r["answer"] is None}
        for row, decision in zip(rows, review["rows"], strict=True):
            counts["rows"] += 1
            if decision["decision"] == "unreviewed" or (row["group"], row["index"]) in pending:
                continue
            counts["final"] += 1
            comparison = exporter.compare_recommendation(row, decision)
            outcome = comparison["identity_outcome"]
            counts[outcome] += 1
            spelling = comparison["ocr_spelling_changed"]
            star = row["star"] != decision["star"]
            identity = outcome == "changed_identity"
            counts["spelling"] += spelling
            classify_name(counts, row["raw_text"], decision["observed_name"])
            counts["star"] += star
            retry = row.get("retry", {})
            if retry.get("status") == "suggestion":
                counts["offered"] += 1
                candidate = retry["candidate"]
                counts["matched"] += (candidate["app_sids"] == [decision["app_sid"]]
                                      and all(candidate[k] == decision[k]
                                              for k in ("factor_group_id", "factor_id", "star")))
            if spelling or star or identity:
                key = (decision["factor_group_id"], decision["master_name"])
                changes[key] += 1
    def metric(key, denominator):
        n = counts[key]
        return {"count": n, "denominator": denominator, "rate": n / denominator if denominator else None}

    final = counts["final"]
    empty = counts["no_initial_candidate"]
    return {"status": "ok", "completed": False, "sessions": len(sessions),
            "legacy_sessions": counts["legacy_sessions"], "ready_sessions": counts["ready_sessions"], "rows": counts["rows"],
            "final_rows": final, "pending_rows": counts["rows"] - final,
            "ocr_name_changed": metric("spelling", final),
            "normalized_only": metric("normalized_only", final), "persistent_name_changed": metric("persistent", final),
            "circle_missing": metric("circle_missing", final), "circle_substituted": metric("circle_substituted", final),
            "circle_extra": metric("circle_extra", final),
            "circle_by_mark": {mark: metric(mark, final) for mark in ("○", "◎")},
            "star_changed": metric("star", final),
            "empty_initial": metric("no_initial_candidate", final),
            "unselectable_first": metric("initial_candidate_unselectable", final),
            "first_identity_changed": metric("changed_identity", counts["same_identity"] + counts["changed_identity"]),
            "retry_offered": metric("offered", empty), "retry_matched": metric("matched", counts["offered"]),
            "changed_factors": [{"factor_group_id": group, "master_name": name, "rows": n}
                                for (group, name), n in sorted(changes.items(), key=lambda pair: (-pair[1], pair[0]))]}


def dispatch(command, request, *, retry_empty_candidates=False):
    if type(request) is not dict:
        raise ValueError("Request must be a JSON object")
    version = request.get("schema_version", SCHEMA_VERSION)
    if type(version) is not int or version != SCHEMA_VERSION:
        raise ValueError("Unsupported request schema_version")
    if command not in OPERATIONS:
        raise ValueError("Unsupported command")
    if command == "lookup":
        return lookup(request)
    if command == "review-diff":
        return review_differences(request)
    args, work = common_args(request)
    if command == "run":
        # Reserve a fresh run. Failed/cancelled runs remain evidence, never reused.
        try:
            work.mkdir(parents=True, exist_ok=False)
        except FileExistsError as error:
            if not work.exists():
                raise
            raise WorkDirectoryExists("The requested working directory already exists") from error
        with redirect_stdout(sys.stderr):
            result = kr.run(argparse.Namespace(**vars(args), output=args.diagnostics,
                                               retry_empty_candidates=retry_empty_candidates))
            if result != 2:
                raise ValueError("Diagnostic producer did not return needs-review")
            exporter.prepare_review(args)
    ctx = exporter.load_context(args)
    if command == "save-review":
        return save_review(ctx, args, work, request)
    value = session(ctx, args, work)
    if command != "export" or not value["ready_to_export"]:
        return value
    output, evidence = absolute_path(request, "output"), absolute_path(request, "evidence_output")
    no_links(Path(request["output"]))
    no_links(Path(request["evidence_output"]))
    if output == args.review or evidence == work or evidence in work.parents:
        raise ValueError("Export must preserve the review working directory")
    args.output, args.evidence_output = output, evidence
    args.replace_sha256 = pinned_hash(request, "replace_sha256") if request.get("replace_sha256") else None
    result = exporter.export(args)
    if not result.get("completed") or kr.digest(output) != result["output_sha256"]:
        raise ValueError("Published derived output hash mismatch")
    receipt = exporter.read_json(evidence / "comparison.json")
    if receipt["output_sha256"] != result["output_sha256"]:
        raise ValueError("Published receipt hash mismatch")
    exporter.validate_allowed_changes(ctx.record, exporter.read_json(output))
    return {**result, "status": "completed", "output": str(output), "evidence_output": str(evidence)}


class JsonParser(argparse.ArgumentParser):
    def error(self, message):
        raise ValueError(message)


def main(argv=None):
    command, request, report = None, {}, None
    stage = "arguments"
    actions = {
        "arguments": "Use --request and/or an explicit --config; consult --help.",
        "configuration": "Correct the named fields in a separate local config/request; originals are unchanged.",
        "report": "Select a fresh absolute report in a separate existing private directory.",
        "dispatch": "Check paths and pins with preflight --for COMMAND; preserve existing sessions, outputs and locks.",
        "preflight": "Correct failed checks; preflight never repairs inputs or installs dependencies.",
    }
    try:
        parser = JsonParser(description=__doc__)
        parser.add_argument("command", choices=COMMANDS)
        parser.add_argument("--request", type=Path)
        parser.add_argument("--config", type=Path)
        parser.add_argument("--for", dest="target", choices=OPERATIONS)
        parser.add_argument("--report", type=Path)
        parser.add_argument("--retry-empty-candidates", action="store_true",
                            help="Run one 2x bicubic retry on originally empty candidate rows")
        args = parser.parse_args(argv)
        command = args.command
        if command == "review-diff" and args.report:
            raise ValueError("review-diff is read-only; use stdout instead of --report")
        if args.retry_empty_candidates and command != "run":
            raise ValueError("--retry-empty-candidates is supported only for run")
        if not args.request and not args.config:
            raise ValueError("Provide --request and/or --config explicitly")
        if command != "preflight" and args.target:
            raise ValueError("--for is supported only for preflight")
        if command == "preflight" and args.report:
            raise ValueError("preflight is read-only; --report is not supported")
        stage = "configuration"
        settings = cli.object_json(args.config) if args.config else {}
        override = cli.object_json(args.request) if args.request else {}
        target = args.target or "run" if command == "preflight" else command
        if command == "review-diff" and "reviews" in override:
            if not isinstance(override["reviews"], list):
                raise ValueError("Expected a reviews list")
            request = {**override, "reviews": [cli.build_request(settings, entry, command)
                                               for entry in override["reviews"]]}
        else:
            request = (cli.build_request(settings, override, target)
                       if args.config or command == "preflight" else override)
        if args.report:
            stage = "report"
            report = cli.open_report(sys.modules[__name__], args.report, request, (args.config, args.request), settings)
        stage = "preflight" if command == "preflight" else "dispatch"
        with redirect_stdout(sys.stderr):
            value = (cli.preflight(sys.modules[__name__], request, target, settings)
                     if command == "preflight" else dispatch(command, request,
                                                             retry_empty_candidates=args.retry_empty_candidates))
        code = 1 if value["status"] == "error" else 2 if value["status"] == "needs_review" else 0
    except Exception as error:
        value = {"status": "error", "completed": False, "error_type": type(error).__name__,
                 "message": str(error), "stage": stage, "error_code": f"{stage}_failed", "action": actions[stage]}
        if isinstance(error, WorkDirectoryExists):
            value.update(error_type="FileExistsError", reason="working_dir_exists")
        elif isinstance(error, StaleReviewTools):
            value.update(error_type="ValueError", reason="stale_review_tools")
        if isinstance(error, cli.ConfigurationError):
            value["issues"] = error.issues
        code = 1
    value.update(schema_version=SCHEMA_VERSION, command=command)
    if report is not None:
        try:
            with report:
                json.dump(cli.report_value(sys.modules[__name__], command, request, value, code),
                          report, ensure_ascii=False, sort_keys=True, allow_nan=False)
                report.write("\n")
                report.flush()
                os.fsync(report.fileno())
        except Exception as error:
            # Preserve the command's actual outcome; never turn a completed export into a retry signal.
            value["report_error"] = {"error_type": type(error).__name__, "message": str(error),
                                     "action": "Preserve command outputs; inspect the partial private report separately."}
    print(json.dumps(value, ensure_ascii=False, allow_nan=False))
    return code


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
        sys.stderr.reconfigure(encoding="utf-8")
    raise SystemExit(main())

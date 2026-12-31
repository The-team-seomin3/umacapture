"""Explicit local configuration, read-only preflight and opt-in diagnostic receipts."""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from datetime import datetime, timezone
import hashlib
import importlib.metadata
import importlib.util
import json
import os
from pathlib import Path
import struct
import sys
import re
import shutil
import stat
import tempfile
import unicodedata
import uuid
import zipfile
import zlib
from types import SimpleNamespace

import kr_factor_export as exporter
import kr_factor_ocr as kr

COMMON = {"capture", "master", "master_sha256", "factor_info", "factor_info_sha256",
          "module_version", "model", "working_dir"}
SETTINGS = {"interpreter", "adapter", "output_root"}
EXTRA = {"review-diff": {"legacy_review_sha256"},
         "lookup": {"query", "star", "offset", "limit"},
         "save-review": {"review", "expected_review_sha256"},
         "export": {"output", "evidence_output", "replace_sha256"}}
PINS = {"rapidocr": ("3.10.0", "rapidocr"), "onnxruntime": ("1.31.1", "onnxruntime"),
        "opencv-python-headless": ("4.13.0.92", "cv2"), "numpy": ("2.5.4", "numpy")}


class ConfigurationError(ValueError):
    def __init__(self, issues):
        self.issues = issues
        super().__init__("Invalid configuration/request: " + "; ".join(issues))


def object_json(path):
    value = exporter.read_json(path)
    if type(value) is not dict:
        raise ValueError("Expected a JSON object")
    return value


def build_request(config, override, command):
    """Deterministic allowlisted merge; never discovers or changes settings."""
    issues = []
    for label, value, allowed in (("config", config, COMMON | SETTINGS | {"schema_version"}),
                                  ("request", override, COMMON | EXTRA.get(command, set()) | {"schema_version"})):
        if type(value) is not dict:
            issues.append(f"{label} must be an object")
            continue
        for key in sorted(set(value) - allowed):
            # Do not echo arbitrary field values into diagnostics.
            issues.append(f"{label}: unknown field {key}")
        if "schema_version" in value and (type(value["schema_version"]) is not int or value["schema_version"] != 1):
            issues.append(f"{label}.schema_version must be integer 1")
        for key in sorted(set(value) & (COMMON | SETTINGS | {"output", "evidence_output", "replace_sha256", "expected_review_sha256",
                                                               "legacy_review_sha256"})):
            item = value[key]
            if not isinstance(item, str) or not item.strip():
                issues.append(f"{label}.{key} must be nonempty text")
            elif key.endswith("sha256"):
                if len(item) != 64 or any(c not in "0123456789abcdefABCDEF" for c in item):
                    issues.append(f"{label}.{key} must be SHA256 hex")
            elif not Path(item).is_absolute():
                issues.append(f"{label}.{key} must be an absolute local path")
        if "query" in value and not isinstance(value["query"], str):
            issues.append("query must be text")
        for key, minimum, maximum in (("star", 1, 3), ("offset", 0, sys.maxsize), ("limit", 1, 200)):
            if key in value and not (key == "star" and value[key] is None):
                if type(value[key]) is not int or not minimum <= value[key] <= maximum:
                    issues.append(f"{key} must be integer {minimum} through {maximum}")
        if "review" in value and type(value["review"]) is not dict:
            issues.append("review must be an object")
    if issues:
        raise ConfigurationError(issues)
    merged = {"schema_version": 1, **{k: v for k, v in config.items() if k in COMMON}, **override}
    return dict(sorted(merged.items()))


def preflight(app, request, command, settings=None):
    """No OCR, DB open/copy, runtime import, directory creation, lock or review writes."""
    checks, paths, hashes, parsed = [], {}, {}, {}

    def check(field, stage, action, operation):
        try:
            detail = operation()
            checks.append({"field": field, "stage": stage, "status": "passed", "detail": detail})
            return True
        except Exception as error:
            checks.append({"field": field, "stage": stage, "status": "failed",
                           "code": type(error).__name__, "message": str(error), "action": action})
            return False

    def require(condition, message):
        if not condition:
            raise ValueError(message)

    required = {"master", "factor_info"} if command == "lookup" else {"capture", "master", "factor_info",
                                                                          "module_version", "model", "working_dir"}
    if command == "export":
        required |= {"output", "evidence_output"}
    for key in sorted(required):
        def path_check(key=key):
            paths[key] = app.absolute_path(request, key)
            if key in {"working_dir", "output", "evidence_output"}:
                app.no_links(Path(request[key]))
            elif key == "capture":
                require(paths[key].is_dir(), "Capture directory is missing")
            else:
                require(paths[key].is_file(), f"{key} file is missing")
            return "Absolute path checked"
        check(key, "paths", "Select an explicit existing input or separate local destination.", path_check)

    for key, pin in (("master", "master_sha256"), ("factor_info", "factor_info_sha256"), ("model", None)):
        if key not in required:
            continue
        def pin_check(key=key, pin=pin):
            expected = app.pinned_hash(request, pin) if pin else kr.MODEL_SHA256
            path = paths.get(key)
            require(path is not None and path.is_file(), f"Cannot check {key} identity without a readable file")
            hashes[key] = kr.digest(path)
            require(hashes[key] == expected, f"{key} SHA256 mismatch")
            return {"sha256": hashes[key]}
        check(pin or "model_sha256", "pins", "Provide the matching immutable input and exact expected pin.", pin_check)

    if "master" in paths:
        def master_check():
            master = paths["master"]
            with master.open("rb") as stream:
                require(stream.read(16) == b"SQLite format 3\x00", "Master is not a SQLite file")
            wal = Path(str(master) + "-wal")
            require(not wal.exists() or wal.stat().st_size == 0, "Master has pending WAL")
            return "SQLite header and no pending WAL checked; database not opened"
        check("master_snapshot", "metadata", "Select a stable standalone snapshot; do not checkpoint the original.", master_check)

    if "factor_info" in paths:
        def factor_check():
            data = exporter.read_json(paths["factor_info"])
            kr.Resolver([], data)
            return "Factor module JSON structure checked; master mapping is not validated"
        check("factor_info", "metadata", "Select factor_info.json from the matching capture module.", factor_check)

    if command != "lookup" and "capture" in paths:
        for name in ("record.json", "prediction.json", "factor.json", "factor.png"):
            def source_check(name=name):
                path = paths["capture"] / name
                hashes[name] = kr.digest(path)
                if name.endswith(".json"):
                    parsed[name] = object_json(path)
                    if name == "record.json":
                        exporter.full_record(parsed[name])
                else:
                    with path.open("rb") as stream:
                        header = stream.read(24)
                    require(len(header) == 24 and header[:8] == b"\x89PNG\r\n\x1a\n" and header[12:16] == b"IHDR",
                            "factor.png has no PNG/IHDR header")
                    parsed["dimensions"] = struct.unpack(">II", header[16:24])
                return {"sha256": hashes[name]}
            check(name, "capture", "Select a complete preserved three-tab capture.", source_check)
        if all(k in parsed for k in ("record.json", "prediction.json", "factor.json", "dimensions")):
            check("geometry", "capture", "Use matching record/prediction/geometry and full factor image.",
                  lambda: {"rows": len(kr.capture_rows(parsed["record.json"], parsed["prediction.json"],
                                                     parsed["factor.json"], *parsed["dimensions"]))})
        if "module_version" in paths:
            def module_check():
                module = object_json(paths["module_version"])
                record = parsed.get("record.json")
                require(record is not None, "Record metadata unavailable")
                for key in ("region", "recognizer_version"):
                    require(module[key] == record["metadata"][key], f"Module/record {key} mismatch")
                hashes["module_version"] = kr.digest(paths["module_version"])
                return "Module/record identity checked"
            check("module_version", "metadata", "Select version_info.json matching this original record.", module_check)

    if "working_dir" in paths:
        def work_check():
            work = paths["working_dir"]
            protected = [p if k == "capture" else p.parent for k, p in paths.items()
                         if k in {"capture", "master", "factor_info", "module_version", "model"}]
            require(not any(work == p or p in work.parents or work in p.parents for p in protected),
                    "working_dir overlaps protected inputs")
            if command == "run":
                require(not work.exists(), "Working path already exists; use load for an existing session or a fresh path")
            else:
                require(work.is_dir(), "Existing session directory is missing; run requires a fresh path")
                for relative in ("diagnostics/diagnostic.json", "review.json"):
                    app.no_links(work / relative)
                    object_json(work / relative)
                require(not (work / ".review.json.lock").exists(), "Review writer lock exists; preserve it")
            ancestor = work.parent
            while not ancestor.exists():
                ancestor = ancestor.parent
            require(ancestor.is_dir() and os.access(ancestor, os.W_OK | os.X_OK), "Working parent is not accessible/writable")
            return "Fresh path checked" if command == "run" else "Saved session presence/JSON checked; full validation deferred"
        check("working_dir", "session", "Resume only a matching complete session; preserve partial work and locks.", work_check)

    if command == "save-review":
        def draft_check():
            require(type(request.get("review")) is dict, "save-review requires an explicit review object")
            expected = app.pinned_hash(request, "expected_review_sha256")
            require("working_dir" in paths, "Existing working path unavailable")
            require(kr.digest(paths["working_dir"] / "review.json") == expected, "Saved review hash differs; reload")
            return "Draft presence and optimistic hash checked; full immutable/review validation deferred"
        check("review", "request", "Load the current session and supply its review plus exact last review hash.", draft_check)

    if command == "export":
        for key in ("output", "evidence_output"):
            if key not in paths:
                continue
            def output_check(key=key):
                p = paths[key]
                require(all(k in paths for k in ("capture", "master", "factor_info", "module_version", "working_dir")),
                        "Input/session paths unavailable for destination checks")
                work = paths["working_dir"]
                input_dirs = [paths["capture"], work / "diagnostics", paths["master"].parent,
                              paths["factor_info"].parent, paths["module_version"].parent]
                if key == "output":
                    inputs = {n: paths["capture"] / n for n in ("record.json", "prediction.json", "factor.json", "factor.png")}
                    inputs.update({k: v for k, v in paths.items() if k in {"master", "factor_info", "module_version", "model"}})
                    context = SimpleNamespace(input_dirs=input_dirs, paths=inputs, master=paths["master"])
                    exporter.destination(SimpleNamespace(output=p, capture=paths["capture"], review=work / "review.json"), context)
                    expected = app.pinned_hash(request, "replace_sha256") if request.get("replace_sha256") else None
                    actual = kr.digest(p) if p.exists() else None
                    require(actual == expected, "Existing output needs its exact pin; absent output needs no replacement pin")
                    require(not p.with_name(f".{p.name}.lock").exists(), "Output lock exists; preserve it")
                else:
                    require(not any(p == q or q in p.parents for q in input_dirs), "Evidence destination overlaps inputs")
                    require(not p.exists(), "Evidence output already exists")
                    output = paths.get("output")
                    require(output is None or p not in (output, output.parent), "Evidence conflicts with output")
                require(work is None or p != work and p not in work.parents, "Destination would replace session")
                return "Destination inspected without writing"
            check(key, "destinations", "Select separate destinations; do not remove locks or replace evidence.", output_check)

    check("python", "runtime", "Use a configured Python 3.12+ interpreter.",
          lambda: require(sys.version_info >= (3, 12), "Python 3.12+ required"))
    runtime = PINS if command == "run" else {k: v for k, v in PINS.items() if k in {"numpy", "opencv-python-headless"}}
    if command == "lookup":
        runtime = {}
    for package, (version, module) in runtime.items():
        def runtime_check(package=package, version=version, module=module):
            installed = importlib.metadata.version(package)
            require(installed == version, f"{package} requires {version}; installed {installed}")
            require(importlib.util.find_spec(module) is not None, f"{module} cannot be discovered")
            return {"version": installed, "module_discoverable": True, "loaded": False}
        check(package, "runtime", "Select the existing pinned runtime; preflight never installs packages.", runtime_check)
    for key, value in sorted((settings or {}).items()):
        if key not in SETTINGS:
            continue
        def setting_check(key=key, value=value):
            p = Path(value)
            if key == "interpreter":
                require(p.is_file() and os.access(p, os.X_OK), "Configured interpreter is unavailable")
                require(p.resolve() == Path(sys.executable).resolve(), "Invoke the configured interpreter explicitly")
            elif key == "adapter":
                require(p.is_file() and p.resolve() == Path(app.__file__).resolve(), "Invoke the configured adapter explicitly")
            return "Configured path inspected; output_root is not an export destination"
        check(key, "configuration", "Use explicit Linux-local configuration; settings are not repaired automatically.", setting_check)
    failed = sum(c["status"] == "failed" for c in checks)
    return {"status": "error" if failed else "ok", "completed": False, "target_command": command,
            "stage": "preflight", "checks": checks, "failed_checks": failed,
            "error_code": "prerequisites_failed" if failed else None,
            "action": "Inspect failed checks; preserve inputs and existing sessions/locks.",
            "error_type": "PreflightError" if failed else None,
            "message": f"{failed} prerequisite checks failed" if failed else "Read-only prerequisite checks passed",
            "request_sha256": hashlib.sha256(exporter.canonical(request).encode()).hexdigest(),
            "not_tested": ["native runtime loading/inference", "full image decode/crop-pixel checks",
                           "master SQL schema/provenance/mapping", "saved tool/crop/review bindings and export readiness"]}


def open_report(app, path, request, source_files, settings=None):
    """Reserve an explicit private report before any mutating operation."""
    raw = Path(path)
    if not raw.is_absolute():
        raise ValueError("report must be an explicit absolute local path")
    app.no_links(raw)
    target = raw.resolve()
    protected = [Path(kr.__file__).resolve().parent, Path(app.__file__).resolve().parent]
    if (settings or {}).get("output_root"):
        protected.append(Path(settings["output_root"]).resolve())
    for key in ("capture", "master", "factor_info", "module_version", "model", "working_dir", "output", "evidence_output"):
        if key in request:
            p = app.absolute_path(request, key)
            protected.append(p if key in {"capture", "working_dir", "evidence_output"} else p.parent)
    for source in source_files:
        if source is not None and target == Path(source).resolve():
            raise ValueError("Report cannot replace a configuration/request file")
    if any(target == p or p in target.parents or target in p.parents for p in protected):
        raise ValueError("Report must be separate from source/input/work/output locations")
    if not target.parent.is_dir():
        raise ValueError("Create/select a private report directory explicitly first")
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    return os.fdopen(os.open(target, flags, 0o600), "w", encoding="utf-8")


def report_value(app, command, request, result, code):
    identities = {}
    candidates = {"adapter": Path(app.__file__), "cli": Path(__file__), "producer": Path(kr.__file__),
                  "exporter": Path(exporter.__file__)}
    for key in ("master", "model", "factor_info", "module_version", "output"):
        if isinstance(request.get(key), str):
            candidates[key] = Path(request[key])
    if isinstance(request.get("capture"), str):
        candidates.update({n: Path(request["capture"]) / n for n in ("record.json", "prediction.json", "factor.json", "factor.png")})
    for key, path in candidates.items():
        try:
            identities[key] = {"sha256": kr.digest(path)} if path.is_file() else {"status": "unavailable"}
        except OSError:
            identities[key] = {"status": "unreadable"}
    diagnostic = {k: result[k] for k in ("error_type", "error_code", "action") if isinstance(result.get(k), str)}
    return {"report_version": 1, "command": command, "exit_code": code, "diagnostic": diagnostic,
            "status": result["status"], "stage": result.get("stage", "dispatch"),
            "request_sha256": hashlib.sha256(exporter.canonical(request).encode()).hexdigest(),
            "python": sys.version.split()[0], "files": identities,
            "note": "Private local receipt. No raw request, review, OCR rows or arbitrary fields are retained."}


# Offline #176 evidence exchange. Never import or execute a member of an archive.
SOURCE_FILES = ("record.json", "prediction.json", "factor.json", "factor.png")
DEPENDENCIES = ("factor_info.json", "version_info.json", "master", "model")
TOOL_NAMES = ("kr_factor_ocr.py", "kr_factor_export.py", "kr_factor_app.py", "kr_factor_cli.py")
METRICS = "review-diff-v1"
LIMIT = 2 * 1024**3
EVIDENCE_ERRORS = (ValueError, TypeError, KeyError, AttributeError, OSError, RuntimeError, EOFError,
                   zipfile.BadZipFile, zlib.error, OverflowError, IndexError)


class IncompatibleEvidence(ValueError):
    """A recognized evidence format cannot be interpreted by this receiver."""


def require(condition, message):
    if not condition:
        raise ValueError(message)


def tool_identity(data):
    return hashlib.sha256(data.replace(b"\r\n", b"\n")).hexdigest()


def tool_paths():
    return {name: Path(__file__).resolve().with_name(name) for name in TOOL_NAMES}


def capture_id(record):
    metadata = record["metadata"]
    value = metadata["record_id"]["self"]
    require(isinstance(value, str) and str(uuid.UUID(value)) == value, "Expected canonical capture UUID")
    layout = metadata.get("record_type", "Standard")
    require(layout in ("Standard", "InheritanceOnly"), "Unsupported capture layout")
    return value, layout


def register(sessions, entry, rows, review):
    key = entry["capture_id"]
    previous = sessions.get(key)
    if previous is not None:
        require(previous[0] == entry, "Conflicting evidence for capture UUID")
        return
    sessions[key] = (entry, (rows, {"review": review, "ready_to_export": True}, False))


def cohort_key(entry):
    scope = {k: entry["files"][k] for k in DEPENDENCIES}
    scope.update(layout=entry["layout"], tools=entry["tools"])
    return exporter.canonical(scope)


def metrics(app, sessions):
    cohorts = defaultdict(list)
    for entry, session in sessions.values():
        cohorts[cohort_key(entry)].append(session)
    return {"metrics_version": METRICS, "sessions": len(sessions),
            "cohorts": [{"scope": json.loads(key), "metrics": app.summarize_reviews(rows)}
                        for key, rows in sorted(cohorts.items())]}


def package(app, plan, output, revision):
    require(re.fullmatch("[0-9a-f]{40}", revision), "Expected a full supplier revision")
    require(output.is_absolute() and output.parent.is_dir(), "Use an absolute private output path")
    app.no_links(output)
    output = output.resolve()
    require(not output.exists(), "Use a new archive path")
    requests = plan.get("reviews", [plan])
    require(isinstance(requests, list) and requests, "Expected a nonempty review list")
    if "reviews" in plan:
        require(set(plan) == {"reviews"}, "Unexpected plan fields")
    objects, sessions, snapshots = {}, {}, []
    tools = tool_paths()
    tool_hashes = {name: kr.digest(path) for name, path in tools.items()}
    normalized = {name: tool_identity(tools[name].read_bytes()) for name in TOOL_NAMES[:2]}
    for name, path in tools.items():
        objects[tool_hashes[name]] = path
        require(not output.is_relative_to(path.parent), "Keep archive outside the tool directory")
    for request in requests:
        request = build_request({}, request, "load")
        for key in ("capture", "working_dir", "master", "factor_info", "module_version", "model"):
            app.no_links(Path(request[key]))
        args, work = app.common_args(request)
        require(not output.is_relative_to(work), "Keep archive outside the review directory")
        ctx = exporter.load_context(args)
        saved = app.session(ctx, args, work)
        require(saved["ready_to_export"], "Incomplete or unanswered review")
        capture, layout = capture_id(ctx.record)
        files = {k: p for k, p in ctx.paths.items() if not k.startswith("tool:")}
        files.update(review=args.review, master=args.master, model=args.model)
        hashes = {k: kr.digest(p) for k, p in files.items()}
        require(hashes["review"] == saved["review_sha256"] and hashes["master"] == args.master_sha256
                and hashes["model"] == kr.MODEL_SHA256, "Review or dependency changed")
        require(all(hashes[k] == ctx.hashes[k] for k in files if k in ctx.hashes), "Source changed")
        for k, path in files.items():
            app.no_links(path)
            require(not output.is_relative_to(path.parent), "Keep archive outside input directories")
            objects[hashes[k]] = path
        entry = {"capture_id": capture, "layout": layout, "files": hashes, "tools": normalized}
        register(sessions, entry, ctx.rows, saved["review"])
        snapshots.append((ctx, files, hashes))
    manifest = {"version": 1, "revision": revision, "unicode": unicodedata.unidata_version,
                "tools": tool_hashes, "entries": [sessions[k][0] for k in sorted(sessions)],
                "summary": metrics(app, sessions)}
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        staged = Path(tmp) / "source.zip"
        with zipfile.ZipFile(staged, "x", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("manifest.json", exporter.encoded(manifest))
            for digest, path in sorted(objects.items()):
                archive.write(path, "objects/" + digest)
        pin = kr.digest(staged)
        verify_archive(app, staged, pin, {})
        for ctx, files, hashes in snapshots:
            ctx.unchanged()
            require(all(kr.digest(path) == hashes[k] for k, path in files.items()), "Input changed during packaging")
        require(all(kr.digest(p) == tool_hashes[k] for k, p in tools.items()), "Tool changed during packaging")
        # Exclusive publication never replaces a previous archive.
        with output.open("xb") as stream, staged.open("rb") as source:
            shutil.copyfileobj(source, stream)
        require(kr.digest(output) == pin, "Archive readback mismatch")
    return {"archive_sha256": pin, "summary": manifest["summary"]}


def verify_archive(app, path, pin, retained, *, pixels=None):
    """Check integrity, compatibility and our own metric conversion, not supplier review."""
    app.no_links(path)
    require(re.fullmatch("[0-9a-f]{64}", pin) and kr.digest(path) == pin, "Archive digest mismatch")
    sessions = {}
    with zipfile.ZipFile(path) as archive:
        members = archive.infolist()
        names = [item.filename for item in members]
        require(len(names) == len(set(names)) and "manifest.json" in names, "Duplicate or missing member")
        require(sum(item.file_size for item in members) <= LIMIT, "Archive exceeds limit")
        for item in members:
            require(not item.is_dir() and stat.S_IFMT(item.external_attr >> 16) in (0, stat.S_IFREG)
                    and not item.flag_bits & 1 and item.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)
                    and (item.filename == "manifest.json" or re.fullmatch("objects/[0-9a-f]{64}", item.filename)),
                    "Unsafe archive member")
        raw_manifest = archive.read("manifest.json")
        manifest = json.loads(raw_manifest)
        require(exporter.encoded(manifest) == raw_manifest, "Noncanonical manifest")
        require(type(manifest["version"]) is int, "Invalid evidence version")
        if manifest["version"] != 1:
            raise IncompatibleEvidence("Unsupported evidence version")
        require(set(manifest) == {"version", "revision", "unicode", "tools", "entries", "summary"}
                and type(manifest["unicode"]) is str and re.fullmatch("[0-9a-f]{40}", manifest["revision"]),
                "Invalid evidence manifest")
        if manifest["unicode"] != unicodedata.unidata_version:
            raise IncompatibleEvidence("Unsupported Unicode version")
        tools, entries = manifest["tools"], manifest["entries"]
        require(set(tools) == set(TOOL_NAMES) and type(entries) is list and entries, "Incomplete evidence")
        expected = set(tools.values())
        for entry in entries:
            require(set(entry) == {"capture_id", "layout", "files", "tools"}, "Invalid capture entry")
            expected.update(entry["files"].values())
        require(set(names) == {"manifest.json"} | {"objects/" + digest for digest in expected},
                "Archive inventory mismatch")
        for digest in expected:
            with archive.open("objects/" + digest) as stream:
                require(hashlib.file_digest(stream, "sha256").hexdigest() == digest, "Member digest mismatch")
        normalized = {name: tool_identity(archive.read("objects/" + tools[name])) for name in TOOL_NAMES[:2]}

        for entry in entries:
            files = entry["files"]
            require(entry["tools"] == normalized, "Supplier tool identity mismatch")

            def read(key):
                return json.loads(archive.read("objects/" + files[key]).decode("utf-8-sig"))

            record, diagnostic, review = read("record.json"), read("diagnostic"), read("review")
            require(capture_id(record) == (entry["capture_id"], entry["layout"]), "Capture identity mismatch")
            bindings = review["bindings"]
            require(bindings["tool_sha256"] == {k: tools[k] for k in TOOL_NAMES[:2]}
                    and bindings["diagnostic_sha256"] == files["diagnostic"]
                    and bindings["master_sha256"] == files["master"]
                    and bindings["model_sha256"] == files["model"] == diagnostic["model_sha256"]
                    and bindings["inputs_sha256"] == {k: files[k] for k in SOURCE_FILES + DEPENDENCIES[:2]},
                    "Supplier binding mismatch")
            require(diagnostic["inputs_sha256"] == {**bindings["inputs_sha256"], "model": files["model"]}
                    and diagnostic["source_metadata"] == record["metadata"]
                    and diagnostic["module"] == read("version_info.json")
                    and diagnostic["master"]["snapshot"] == bindings["master_snapshot"]
                    and files["master"] in diagnostic["master"]["files"].values(),
                    "Diagnostic provenance mismatch")
            required = set(SOURCE_FILES + DEPENDENCIES) | {"diagnostic", "review"}
            rows = diagnostic["rows"]
            require(type(diagnostic["diagnostic_version"]) is int and type(review["review_version"]) is int,
                    "Invalid review or diagnostic version")
            if diagnostic["diagnostic_version"] not in (1, 2) or review["review_version"] != 1:
                raise IncompatibleEvidence("Incompatible review or diagnostic format")
            require(len(rows) == len(review["rows"]) == len(bindings["rows"]) > 0, "Row coverage mismatch")
            for row, bound, decision in zip(rows, bindings["rows"], review["rows"], strict=True):
                require(row["group"] in kr.GROUPS and all(row[k] == bound[k] == decision[k]
                        for k in ("group", "index", "name_rect", "star_rect"))
                        and all(decision[k] == v for k, v in exporter.original_observations(row).items()),
                        "Review observation mismatch")
                for key, label in (("crop", "name"), ("star_crop", "star")):
                    name = row[key]
                    require(name == f"crops/{row['group']}-{row['index']:03d}-{label}.png"
                            and files[name] == bound[label + "_crop_sha256"], "Crop binding mismatch")
                    require(decision[label + "_crop_sha256"] == files[name], "Review crop pin mismatch")
                    required.add(name)
            require(set(files) == required and len(required) == 10 + 2 * len(rows), "Unexpected capture files")
            require(entry["capture_id"] not in sessions, "Duplicate capture entry")
            register(sessions, entry, rows, review)
            if pixels is not None:
                for row in rows:
                    digest = files[row["crop"]]
                    if digest not in pixels:
                        pixels[digest] = name_pixels(archive.read("objects/" + digest))
        summary = metrics(app, sessions)
        if manifest["summary"]["metrics_version"] != METRICS:
            raise IncompatibleEvidence("Unsupported metrics version")
        require(exporter.canonical(summary) == exporter.canonical(manifest["summary"])
                and all(c["metrics"]["pending_rows"] == 0 for c in summary["cohorts"]),
                "Supplier aggregate differs from local conversion")
    require(kr.digest(path) == pin, "Archive changed during verification")
    for entry, (rows, saved, _) in sessions.values():
        register(retained, entry, rows, saved["review"])
    return manifest


def research_directory(app):
    configured = os.environ.get("UMACAPTURE_RESEARCH_ROOT")
    root = Path(configured) if configured is not None else Path.home() / ".agents/research/umacapture"
    require(root.is_absolute() and root.is_dir(), "Use an existing absolute private research root")
    app.no_links(root)
    directory = root / "issue-176"
    app.no_links(directory)
    return directory


def stored(app, directory, *, pixels=None):
    sessions, archives = {}, {}
    index = directory / "INDEX.md"
    app.no_links(index)
    finalized = {p.name for p in directory.glob("*-codex-factor-evidence-*")}
    if not index.exists():
        require(not finalized, "Unindexed evidence run; recover the private index first")
        return sessions, archives
    for line in index.read_text(encoding="utf-8").splitlines():
        if "-codex-factor-evidence-" not in line:
            continue
        match = re.fullmatch(r"\| (\d{8}T\d{6}Z-codex-factor-evidence-[a-f0-9]{12}) \| ([a-f0-9]{40}); "
                             r"archive ([a-f0-9]{64}) \| Verified \| \[summary\]\(\1/SUMMARY.md\) \| [^|]+ \|", line)
        require(match, "Invalid evidence index entry")
        run, revision, pin = match.groups()
        require(pin not in archives, "Duplicate archive in index")
        source = directory / run / "evidence/source.zip"
        manifest = verify_archive(app, source, pin, sessions, pixels=pixels)
        app.no_links(source.parent / "manifest.json")
        app.no_links(source.parent.parent / "SUMMARY.md")
        require((source.parent / "manifest.json").read_bytes() == exporter.encoded(manifest)
                and (source.parent.parent / "SUMMARY.md").is_file(), "Incomplete stored evidence")
        require(manifest["revision"] == revision, "Supplier revision differs from index")
        require(run.endswith(pin[:12]) and run not in archives.values(), "Run identity mismatch")
        archives[pin] = run
    require(finalized == set(archives.values()), "Index and finalized runs disagree; recover before reuse")
    return sessions, archives


def preflight_batch(app, directory, inputs):
    """Verify packages in isolation, then classify all UUID collisions before planning intake."""
    require(inputs, "Supply at least one archive and independent SHA-256")
    lock = directory / ".factor-evidence.lock"
    require(not lock.exists(), "Evidence intake in progress")
    index = directory / "INDEX.md"
    app.no_links(index)
    initial = index.read_bytes() if index.exists() else None
    retained, archives = stored(app, directory)
    known = {key: entry for key, (entry, _) in retained.items()}
    conflicts = set()
    packages = []
    for number, (path, pin) in enumerate(inputs, 1):
        package = {"input": number}
        sessions = {}
        sizes = {}
        try:
            require(path.is_absolute() and path.is_file(), "Expected an absolute path to a local archive")
            verify_archive(app, path, pin, sessions)
        except IncompatibleEvidence as exc:
            package.update(status="incompatible", reason=str(exc))
        except EVIDENCE_ERRORS:
            package.update(status="invalid", reason="Archive, pin, integrity or binding check failed")
        else:
            package["retained_archive"] = pin in archives
            for key, (entry, (rows, _, _)) in sessions.items():
                sizes[key] = len(rows)
                if known.setdefault(key, entry) != entry:
                    conflicts.add(key)
        packages.append((package, sizes))

    # A later conflicting version invalidates every occurrence, including the first.
    seen = set(retained)
    totals = Counter()
    for package, sizes in packages:
        counts = Counter()
        for key, size in sizes.items():
            if key in conflicts:
                category = "conflicting"
            elif key in seen:
                category = "duplicate"
            else:
                category = "new"
            counts[category] += 1
            counts[category + "_rows"] += size
            seen.add(key)
        if sizes:
            package["status"] = "duplicate"
            if counts["conflicting"]:
                package["status"] = "conflicting"
            elif counts["new"]:
                package["status"] = "new"
        package["coverage"] = batch_coverage(counts)
        totals.update(counts)
    statuses = Counter(p["status"] for p, _ in packages)
    blocked = any(statuses[k] for k in ("invalid", "incompatible", "conflicting"))
    app.no_links(index)
    require((index.read_bytes() if index.exists() else None) == initial, "Index changed during preflight")
    require(not lock.exists(), "Evidence intake in progress")
    categories = ("new", "duplicate", "conflicting", "incompatible", "invalid")
    return {"status": "blocked" if blocked else "valid", "retained_sessions": len(retained),
            "packages": [p for p, _ in packages], "package_counts": {k: statuses[k] for k in categories},
            "coverage": batch_coverage(totals), "conflicting_uuids": len(conflicts),
            "planned_new_sessions": 0 if blocked else totals["new"]}


def batch_coverage(counts):
    return {key: {"sessions": counts[key], "rows": counts[key + "_rows"]}
            for key in ("new", "duplicate", "conflicting")}


def receiver_summary(manifest, pin, new_sessions):
    """Record the receiving program separately from the archived supplier tools."""
    tools = "\n".join(f"- {name} SHA-256 {kr.digest(path)}" for name, path in tool_paths().items())
    summary = manifest["summary"]
    rows = sum(c["metrics"]["final_rows"] for c in summary["cohorts"])
    return f"""# Verified private factor evidence

**Question** Can the receiver retain the supplied reviews and reproduce their metrics?

**Supplier** Revision {manifest['revision']}. Archive SHA-256 {pin}.
[Original ZIP](evidence/source.zip) and [manifest](evidence/manifest.json) retain the member,
dependency and supplier tool digests and the per-cohort metrics.

**Receiver** {sys.platform}, {sys.implementation.name} {sys.version.split()[0]},
Unicode {unicodedata.unidata_version}, metrics {METRICS}. Receiving tool identities:

{tools}

**Commands** Private arguments redacted.

```sh
python -B tool/kr_factor_ocr/kr_factor_cli.py evidence-receive --archive <private ZIP> --sha256 <supplier digest>
python -B tool/kr_factor_ocr/kr_factor_cli.py evidence-aggregate
```

**Expected** Match the supplied archive digest, inventory and member digests,
bind every review and reproduce the supplier's complete per-cohort metrics.

**Observed** Verified the archive, members, bindings and metric conversion.
Sessions matched: {summary['sessions']}. Final rows: {rows}. Cohorts: {len(summary['cohorts'])}.
Newly counted sessions: {new_sessions}. No independent visual review or OCR.
The second command is for later reuse. Issue publication pending.
"""


def receive(app, directory, archive, pin):
    require(re.fullmatch("[0-9a-f]{64}", pin), "Expected an independently supplied archive SHA-256")
    directory.mkdir(exist_ok=True)
    lock = directory / ".factor-evidence.lock"
    lock.mkdir()
    try:
        sessions, archives = stored(app, directory)
        if pin in archives:
            if archive is not None:
                require(kr.digest(archive) == pin, "Supplied archive digest mismatch")
            return {"reused": True, "run": archives[pin], "new_sessions": 0}
        require(archive is not None and archive.is_absolute(), "Supply the missing private archive")
        previous = len(sessions)
        manifest = verify_archive(app, archive, pin, sessions)
        run = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ-codex-factor-evidence-") + pin[:12]
        index = directory / "INDEX.md"
        initial = index.read_bytes() if index.exists() else (
            b"# Issue #176 private evidence\n\n| Run | Commit; scope | Status | Summary | Issue result |\n"
            b"| --- | --- | --- | --- | --- |\n")
        with tempfile.TemporaryDirectory(dir=directory) as tmp:
            staged = Path(tmp) / run
            (staged / "evidence").mkdir(parents=True)
            source = staged / "evidence/source.zip"
            shutil.copyfile(archive, source)
            require(kr.digest(source) == pin, "Stored archive mismatch")
            (staged / "evidence/manifest.json").write_bytes(exporter.encoded(manifest))
            summary = receiver_summary(manifest, pin, len(sessions) - previous)
            (staged / "SUMMARY.md").write_text(summary, encoding="utf-8")
            row = (f"| {run} | {manifest['revision']}; archive {pin} | Verified | "
                   f"[summary]({run}/SUMMARY.md) | Pending |\n").encode()
            updated = initial.rstrip() + b"\n" + row
            temp_index = Path(tmp) / "INDEX.md"
            temp_index.write_bytes(updated)
            require(not (directory / run).exists(), "Run already exists")
            staged.rename(directory / run)
            require(kr.digest(directory / run / "evidence/source.zip") == pin, "Stored archive changed")
            require(not index.exists() or index.read_bytes() == initial, "Index changed during intake")
            temp_index.replace(index)
            require(index.read_bytes() == updated, "Index readback mismatch")
        return {"reused": False, "run": run, "new_sessions": len(sessions) - previous}
    finally:
        lock.rmdir()


def name_pixels(raw):
    """Identify decoded BGR pixels, including dimensions, independent of PNG encoding."""
    import cv2
    import numpy as np

    image = cv2.imdecode(np.frombuffer(raw, dtype=np.uint8), cv2.IMREAD_COLOR)
    require(image is not None, "Unreadable name crop")
    return hashlib.sha256(str(image.shape).encode("ascii") + image.tobytes()).digest()


FACTOR_METRICS = ("ocr_name_changed", "normalized_only", "persistent_name_changed",
                  "circle_missing", "circle_substituted", "circle_extra", "star_changed",
                  "first_identity_changed", "empty_initial", "unselectable_first")


def rate(count, denominator):
    return {"count": count, "denominator": denominator, "rate": count / denominator if denominator else None}


def factor_metrics(app, key, observations):
    """Use the existing #29 calculation on the selected final row pairs."""
    rows, decisions, pixels = zip(*observations, strict=True)
    saved = {"review": {"rows": decisions}, "ready_to_export": False}
    summary = app.summarize_reviews([(rows, saved, False)])
    affected, persistent = set(), set()
    marks = {mark: Counter() for mark in ("○", "◎")}
    changed = 0
    for row, decision, pixel in observations:
        comparison = exporter.compare_recommendation(row, decision)
        if (comparison["ocr_spelling_changed"] or comparison["identity_outcome"] == "changed_identity"
                or row["star"] != decision["star"]):
            changed += 1
            affected.add(pixel)
        classification = Counter()
        app.classify_name(classification, row["raw_text"], decision["observed_name"])
        if classification["persistent"]:
            persistent.add(pixel)
        for mark in marks:
            if classification[mark]:
                marks[mark].update(classification)
    total = len(rows)
    distinct = len(set(pixels))
    return {"factor_group_id": key[0], "master_name": key[1], "occurrences": total,
            "changed_rows": rate(changed, total), "distinct_name_pixels": distinct,
            "distinct_affected_pixels": rate(len(affected), distinct),
            "distinct_persistent_pixels": rate(len(persistent), distinct),
            **{k: summary[k] for k in FACTOR_METRICS},
            "circle_by_mark": {mark: {kind: rate(counts["circle_" + kind], total)
                                      for kind in ("missing", "substituted", "extra")}
                               for mark, counts in marks.items()}}


def align_names(raw, reviewed):
    """Align normalized code points from OCR to review, anchoring paired terminal circles."""
    marks = ("○", "◎")
    paired = raw.endswith(marks) and reviewed.endswith(marks)
    n, m = len(raw) - paired, len(reviewed) - paired
    require((n + 1) * (m + 1) <= 1_000_000, "Name alignment exceeds analysis limit")
    distance = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n, -1, -1):
        distance[i][m] = n - i
    for j in range(m, -1, -1):
        distance[n][j] = m - j
    for i in range(n - 1, -1, -1):
        for j in range(m - 1, -1, -1):
            distance[i][j] = min(distance[i + 1][j + 1] + (raw[i] != reviewed[j]),
                                 distance[i][j + 1] + 1, distance[i + 1][j] + 1)

    edits = []
    ambiguous = False
    i = j = 0
    while i < n or j < m:
        cost = distance[i][j]
        choices = []
        if i < n and j < m and distance[i + 1][j + 1] + (raw[i] != reviewed[j]) == cost:
            choices.append((1, 1, "substitution"))
        if j < m and distance[i][j + 1] + 1 == cost:
            choices.append((0, 1, "omission"))
        if i < n and distance[i + 1][j] + 1 == cost:
            choices.append((1, 0, "insertion"))
        ambiguous |= len(choices) > 1
        di, dj, operation = choices[0]
        before, after = raw[i:i + di], reviewed[j:j + dj]
        i, j = i + di, j + dj
        if before != after:
            terminal = (i == len(raw) and before in marks) or (j == len(reviewed) and after in marks)
            edits.append(("mark" if terminal else "body", operation, before, after))
    if paired and raw[-1] != reviewed[-1]:
        edits.append(("mark", "substitution", raw[-1], reviewed[-1]))
    return edits, ambiguous


def name_differences(app, observations, expected):
    """Count each edit once per row for rates, retaining repeated character events separately."""
    counts = Counter()
    crops = defaultdict(set)
    events = Counter()
    pixels = set()
    for row, decision, pixel in observations:
        pixels.add(pixel)
        raw = app.normalized_name(row["raw_text"])
        reviewed = app.normalized_name(decision["observed_name"])
        if raw == reviewed:
            continue
        edits, ambiguous = align_names(raw, reviewed)
        regions = {edit[0] for edit in edits}
        if regions == {"mark"}:
            category = "mark_only"
        elif regions == {"body"}:
            category = "other"
        else:
            category = "mixed"
        counts[category] += 1
        crops[category].add(pixel)
        if ambiguous:
            counts["ambiguous"] += 1
            crops["ambiguous"].add(pixel)
        events.update(edits)
        for edit in set(edits):
            counts[edit] += 1
            crops[edit].add(pixel)

    categories = ("mark_only", "mixed", "other")
    require(sum(counts[k] for k in categories) == expected, "Persistent difference mismatch")
    total = len(observations)

    def coverage(key):
        return {"rows": rate(counts[key], total), "distinct_pixels": rate(len(crops[key]), len(pixels))}

    return {"categories": {k: coverage(k) for k in categories}, "ambiguous": coverage("ambiguous"),
            "edits": [{"region": key[0], "operation": key[1], "ocr": key[2], "reviewed": key[3],
                       "events": events[key], **coverage(key)}
                      for key in sorted(events, key=lambda k: (-counts[k], k))]}


def factor_report(app, sessions, pixels, *, names=False):
    groups = defaultdict(lambda: defaultdict(list))
    for entry, (rows, saved, _) in sessions.values():
        cohort = groups[cohort_key(entry)]
        review = saved["review"]
        pending = {(r["group"], r["index"]) for r in review.get("owner_handoff", {}).get("requests", [])
                   if r["answer"] is None}
        for row, decision in zip(rows, review["rows"], strict=True):
            if decision["decision"] == "unreviewed" or (row["group"], row["index"]) in pending:
                continue
            key = (decision["factor_group_id"], decision["master_name"])
            cohort[key].append((row, decision, pixels[entry["files"][row["crop"]]]))
    result = metrics(app, sessions)
    result["report_version"] = 1
    for cohort in result["cohorts"]:
        summary = cohort["metrics"]
        grouped = groups[exporter.canonical(cohort["scope"])]
        factors = []
        for key, observations in sorted(grouped.items()):
            factor = factor_metrics(app, key, observations)
            if names:
                factor["name_differences"] = name_differences(
                    app, observations, factor["persistent_name_changed"]["count"])
            factors.append(factor)
        if names:
            observations = [item for group in grouped.values() for item in group]
            cohort["name_differences"] = name_differences(
                app, observations, summary["persistent_name_changed"]["count"])
        require(sum(f["occurrences"] for f in factors) == summary["final_rows"], "Factor coverage mismatch")
        for metric in FACTOR_METRICS:
            for field in ("count", "denominator"):
                require(sum(f[metric][field] for f in factors) == summary[metric][field],
                        "Factor metric mismatch: " + metric)
        for mark in ("○", "◎"):
            require(sum(v["count"] for f in factors for v in f["circle_by_mark"][mark].values())
                    == summary["circle_by_mark"][mark]["count"], "Circle metric mismatch")
        require({(f["factor_group_id"], f["master_name"]): f["changed_rows"]["count"]
                 for f in factors if f["changed_rows"]["count"]}
                == {(f["factor_group_id"], f["master_name"]): f["rows"] for f in summary["changed_factors"]},
                "Changed factor mismatch")
        cohort["factors"] = factors
    return result


def spelling_hints(app, rows):
    """Project the original first candidate without modifying the observation or review."""
    hints = []
    for row in rows:
        if not row["candidates"]:
            continue
        first = row["candidates"][0]
        name = app.normalized_name(first["name_ko"])
        if name not in ("중거리코너○", "중거리직선○"):
            continue
        sids = first["app_sids"]
        if (len(sids) != 1 or type(sids[0]) is not int or sids[0] < 0
                or first["star"] != row["star"]):
            continue
        raw = app.normalized_name(row["raw_text"])
        if raw == name[:-1]:
            reason = "missing_circle"
        elif raw == name[:-1] + "ㅇ":
            reason = "terminal_ieung"
        else:
            continue
        hints.append({"group": row["group"], "index": row["index"], "star": row["star"],
                      "raw_text": row["raw_text"], "suggested_name": first["name_ko"],
                      "reason": reason, "verified": False})
    return hints


def evidence_main(argv=None):
    import kr_factor_app as app

    parser = argparse.ArgumentParser(description="Offline private KR factor review evidence")
    commands = parser.add_subparsers(dest="command", required=True)
    pack = commands.add_parser("evidence-pack")
    pack.add_argument("--request", type=Path, required=True)
    pack.add_argument("--output", type=Path, required=True)
    pack.add_argument("--revision", required=True)
    intake = commands.add_parser("evidence-receive")
    intake.add_argument("--archive", type=Path)
    intake.add_argument("--sha256", required=True)
    batch = commands.add_parser("evidence-preflight")
    batch.add_argument("--archive", nargs=2, action="append", required=True, metavar=("PATH", "SHA256"))
    commands.add_parser("evidence-aggregate")
    commands.add_parser("evidence-factors")
    commands.add_parser("evidence-names")
    hints = commands.add_parser("review-hints", help="Show unconfirmed spellings for a saved review")
    hints.add_argument("--request", type=Path, required=True)
    hints.add_argument("--config", type=Path)
    args = parser.parse_args(argv)
    try:
        if args.command == "evidence-pack":
            result = package(app, object_json(args.request), args.output, args.revision)
        elif args.command == "evidence-receive":
            result = receive(app, research_directory(app), args.archive, args.sha256)
        elif args.command == "evidence-preflight":
            result = preflight_batch(app, research_directory(app), [(Path(path), pin) for path, pin in args.archive])
        elif args.command == "review-hints":
            config = object_json(args.config) if args.config else {}
            request = build_request(config, object_json(args.request), "load")
            loaded = app.dispatch("load", request)
            result = {"status": loaded["status"], "ready_to_export": loaded["ready_to_export"],
                      "review_sha256": loaded["review_sha256"], "hints": spelling_hints(app, loaded["rows"])}
        else:
            pixels = {} if args.command in ("evidence-factors", "evidence-names") else None
            sessions, archives = stored(app, research_directory(app), pixels=pixels)
            require(archives, "No verified evidence available")
            if pixels is None:
                result = metrics(app, sessions)
            else:
                result = factor_report(app, sessions, pixels, names=args.command == "evidence-names")
        print(exporter.canonical(result))
        if result.get("status") == "needs_review":
            return 2
        return 1 if result.get("status") == "blocked" else 0
    except EVIDENCE_ERRORS as exc:
        if args.command == "evidence-preflight":
            print(exporter.canonical({"status": "blocked", "error": "Retained evidence unavailable or invalid",
                                      "planned_new_sessions": 0}))
            return 1
        print(exporter.canonical({"error": str(exc)}))
        return 1


if __name__ == "__main__":
    sys.exit(evidence_main())

"""Synthetic explicit-config/preflight/report regressions; no owner inputs or inference."""
from contextlib import redirect_stderr, redirect_stdout
import io
import json
import os
from pathlib import Path
import stat
import shutil
import sqlite3
import zipfile
import subprocess
import sys
import unittest
from unittest.mock import patch

import kr_factor_app as app
import kr_factor_cli as cli
import kr_factor_ocr as kr
import test_kr_factor_app as fixtures


class CliWorkflow(unittest.TestCase):
    def setUp(self):
        self.f = fixtures.AppAdapter()
        self.f.setUp()
        self.addCleanup(self.f.doCleanups)
        self.root = self.f.fixture.root
        self.request = dict(self.f.request)
        self.config = self.root / "settings.json"
        self.override = self.root / "overrides.json"
        self.config.write_text(json.dumps({**self.request, "interpreter": sys.executable,
                                          "adapter": str(Path(app.__file__).resolve()),
                                          "output_root": str(self.root / "results")}))
        self.override.write_text('{}')
        # Metadata availability is tested independently of this test runner's installed wheels.
        self.versions = {k: v[0] for k, v in cli.PINS.items()}
        self.patch_version = patch.object(cli.importlib.metadata, "version", side_effect=self.versions.__getitem__)
        self.patch_spec = patch.object(cli.importlib.util, "find_spec", return_value=object())
        self.patch_version.start()
        self.patch_spec.start()
        self.addCleanup(self.patch_version.stop)
        self.addCleanup(self.patch_spec.stop)

    def call(self, *args):
        stdout, stderr = io.StringIO(), io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = app.main(list(args))
        self.assertEqual(len(stdout.getvalue().splitlines()), 1)
        return code, json.loads(stdout.getvalue())

    def snapshot(self):
        return {p.relative_to(self.root).as_posix(): ("directory" if p.is_dir() else p.read_bytes())
                for p in self.root.rglob('*')}

    def preflight(self, target="run"):
        return self.call("preflight", "--for", target, "--config", str(self.config))

    def test_review_hints_preserve_saved_session_and_export_gates(self):
        from contextlib import closing

        master = self.f.fixture.master
        with closing(sqlite3.connect(master)) as db, db:
            db.execute("UPDATE factor SET name_ko = '중거리 코너○' WHERE factor_group_id = 1")
            db.execute("UPDATE factor SET name_ko = '중거리 직선○' WHERE factor_group_id = 2")
            db.execute("INSERT INTO factor VALUES (302, 3, 2, '중거리 코너 달인')")
        self.f.request["master_sha256"] = kr.digest(master)
        self.config.write_text(json.dumps(self.f.request))
        self.f.inference.return_value = [("중거리 코너", .9), ("중거리코너ㅇ", .8), ("중거리 직선", .99)]
        initial = self.f.start()
        first, fuzzy, third = initial["rows"]
        self.assertEqual(first["candidates"][0]["app_sids"], [0])
        self.assertEqual(fuzzy["lookup_stage"], "fuzzy")
        self.assertGreater(len(fuzzy["candidates"]), 1)
        self.assertEqual(third["candidates"][0]["app_sids"], [9])

        def read_hints():
            before = self.snapshot()
            stdout = io.StringIO()
            with redirect_stdout(stdout):
                code = cli.evidence_main(["review-hints", "--request", str(self.override),
                                          "--config", str(self.config)])
            self.assertEqual(before, self.snapshot())
            return code, json.loads(stdout.getvalue())

        code, result = read_hints()
        self.assertEqual(code, 2)
        self.assertFalse(result["ready_to_export"])
        self.assertEqual(result["review_sha256"], initial["review_sha256"])
        self.assertEqual([h["reason"] for h in result["hints"]], ["missing_circle", "terminal_ieung", "missing_circle"])
        for row, hint in zip(initial["rows"], result["hints"], strict=True):
            self.assertEqual(hint["suggested_name"], row["candidates"][0]["name_ko"])
            self.assertEqual(hint["raw_text"], row["raw_text"])
            self.assertEqual((hint["group"], hint["index"], hint["star"]), (row["group"], row["index"], 2))
            self.assertFalse(hint["verified"])
        self.assertEqual(self.f.call("load")[1], {**initial, "command": "load"})
        output = self.root / "output/record-kr.json"
        export = {**self.f.request, "output": str(output), "evidence_output": str(self.root / "evidence")}
        self.assertEqual(self.f.call("export", export)[0], 2)
        self.assertFalse(output.exists())
        review = self.f.completed_review(initial)
        for row, hint in zip(review["rows"], result["hints"], strict=True):
            row.update(observed_name=hint["suggested_name"], master_name=hint["suggested_name"])
        review["rows"][2].update(factor_id=202, factor_group_id=2, app_sid=9)
        self.assertEqual(self.f.save(initial, review)[0], 0)
        code, ready = read_hints()
        self.assertEqual(code, 0)
        self.assertTrue(ready["ready_to_export"])
        self.assertEqual(ready["hints"], result["hints"])
        self.assertEqual(self.f.call("export", export)[0], 0)
        self.assertEqual(app.exporter.read_json(output)["factors"],
                         {g: [{"id": sid, "star": 2}] for g, sid in zip(kr.GROUPS, (0, 0, 9), strict=True)})
        self.assertEqual(self.f.inference.call_count, 1)
        self.override.write_text(json.dumps({"master_sha256": "0" * 64}))
        code, failed = read_hints()
        self.assertEqual(code, 1)
        self.assertNotIn("hints", failed)

    def test_spelling_hints_require_matching_first_name_star_and_selectable_sid(self):
        first = dict(name_ko="중거리 코너○", star=2, app_sids=[0])
        row = dict(group="self", index=1, raw_text=" 중거리\t코너 ", star=2, candidates=[first])
        self.assertEqual(len(cli.spelling_hints(app, [row])), 1)
        for raw in ("중거리 코너○", "중거리 코너◎", "중거리 코너o", "중거리 코너ㅇㅇ", "중거리 코너°",
                    "중거리 코너0", "중거리 코너이", "중거리 코너·", "중거리 코", "중거리 직선", "중거리 코너ㅇ○"):
            with self.subTest(raw=raw):
                self.assertEqual(cli.spelling_hints(app, [{**row, "raw_text": raw}]), [])
        for override in ({"star": 1}, {"app_sids": []}, {"app_sids": [0, 1]}, {"app_sids": [False]},
                         {"app_sids": [-1]}, {"name_ko": "중거리 코너◎"}, {"name_ko": "중거리 코너"},
                         {"name_ko": "중거리 직선○"}, {"name_ko": "선입 코너○"}):
            with self.subTest(override=override):
                self.assertEqual(cli.spelling_hints(app, [{**row, "candidates": [{**first, **override}, first]}]), [])
        self.assertEqual(cli.spelling_hints(app, [{**row, "candidates": [], "retry": {"candidate": first}}]), [])
        self.assertEqual(cli.spelling_hints(app, [{**row, "raw_text": "선입 코너",
                                                   "candidates": [{**first, "name_ko": "선입 코너○"}]}]), [])

    def test_config_reuses_actual_flat_settings_with_explicit_request_precedence(self):
        self.override.write_text(json.dumps({"working_dir": str(self.root / "selected-run")}))
        saved = self.config.read_bytes()
        code, value = self.call("run", "--config", str(self.config), "--request", str(self.override))
        self.assertEqual(code, 2, value)
        self.assertEqual(value["working_dir"], str(self.root / "selected-run"))
        self.assertFalse(self.f.work.exists())
        self.assertEqual(self.config.read_bytes(), saved)
        self.assertEqual(self.f.call("load", {**self.request, "working_dir": value["working_dir"]})[0], 2)

    def test_request_merge_is_deterministic_without_mutating_inputs(self):
        config = {"capture": str(self.root), "master_sha256": "A" * 64}
        override = {"working_dir": str(self.root / "new")}
        a = cli.build_request(config, override, "run")
        b = cli.build_request(dict(reversed(list(config.items()))), override, "run")
        self.assertEqual(list(a), sorted(a))
        self.assertEqual(a, b)
        self.assertEqual(config["master_sha256"], "A" * 64)

    def test_strict_schema_types_paths_unknown_keys_and_bad_json(self):
        for bad in ({"schema_version": True}, {"schema_version": 2}, {"capture": 4},
                    {"capture": "relative"}, {"master_sha256": "oops"}, {"secret": "never-store"}):
            self.override.write_text(json.dumps(bad))
            code, value = self.call("run", "--config", str(self.config), "--request", str(self.override))
            self.assertEqual(code, 1, value)
            self.assertEqual(value["stage"], "configuration")
            self.assertTrue(value["issues"])
            self.assertFalse(self.f.work.exists())
        for text in ('{"capture": "a", "capture":"b"}', '{"schema_version":NaN}', '[]', '{bad'):
            self.override.write_text(text)
            self.assertEqual(self.call("run", "--config", str(self.override))[0], 1)
        for data in ({"star": True}, {"offset": -1}, {"limit": 0}, {"query": None}):
            with self.assertRaises(cli.ConfigurationError):
                cli.build_request({}, data, "lookup")

    def test_preflight_success_has_zero_mutations_and_no_inference_or_database_loader(self):
        before = self.snapshot()
        with patch.object(kr, "run", side_effect=AssertionError("No inference")), \
             patch.object(kr, "load_master", side_effect=AssertionError("No database copy/query")):
            code, value = self.preflight()
        self.assertEqual(code, 0, value)
        self.assertEqual(value["failed_checks"], 0)
        self.assertFalse(value["completed"])
        self.assertEqual(before, self.snapshot())
        self.assertFalse(self.f.work.exists())
        self.assertTrue(value["not_tested"])
        self.f.inference.assert_not_called()

    def test_multiple_failures_aggregate_paths_pins_module_and_runtime(self):
        data = json.loads(self.config.read_text())
        data.update(model=str(self.root / "absent.onnx"), master_sha256="0" * 64,
                    module_version=str(self.root / "absent-module.json"))
        self.config.write_text(json.dumps(data))
        self.versions['rapidocr'] = '0.0.0'
        before = self.snapshot()
        code, value = self.preflight()
        self.assertEqual(code, 1)
        self.assertGreaterEqual(value["failed_checks"], 4)
        failures = [c for c in value["checks"] if c["status"] == "failed"]
        self.assertTrue(all(c["action"] for c in failures))
        self.assertIn("rapidocr", {c['field'] for c in failures})
        self.assertEqual(before, self.snapshot())

    def test_runtime_discovery_failure_is_not_a_pass(self):
        self.patch_spec.stop()
        with patch.object(cli.importlib.util, "find_spec", return_value=None):
            code, result = self.preflight()
        self.assertEqual(code, 1)
        self.assertTrue(any(c['stage'] == 'runtime' and c['status'] == 'failed' for c in result['checks']))

    def test_fresh_resume_partial_and_lock_states_are_nonmutating(self):
        self.assertEqual(self.preflight("load")[0], 1)
        self.f.start()
        before = self.snapshot()
        self.assertEqual(self.preflight()[0], 1)
        self.assertEqual(self.preflight("load")[0], 0)
        self.assertEqual(before, self.snapshot())
        lock = self.f.work / '.review.json.lock'
        lock.write_text('retain')
        before = self.snapshot()
        self.assertEqual(self.preflight("load")[0], 1)
        self.assertEqual(before, self.snapshot())
        partial = self.root / "partial"
        partial.mkdir()
        self.override.write_text(json.dumps({"working_dir": str(partial)}))
        self.assertEqual(self.call("preflight", "--for", "load", "--config", str(self.config),
                                   "--request", str(self.override))[0], 1)

    def test_preflight_metadata_wal_and_corrupt_capture_fail_without_changes(self):
        module = Path(self.request['module_version'])
        data = json.loads(module.read_text()); data['region'] = 'incompatible'
        module.write_text(json.dumps(data))
        Path(self.request['master'] + '-wal').write_bytes(b'pending')
        (Path(self.request['capture']) / 'factor.png').write_bytes(b'broken')
        before = self.snapshot()
        code, result = self.preflight()
        self.assertEqual(code, 1)
        self.assertGreaterEqual(result['failed_checks'], 3)
        self.assertEqual(before, self.snapshot())

    def test_preflight_rejects_redirected_work_and_protected_overlap(self):
        redirected = self.root / 'redirect'
        redirected.symlink_to(self.f.fixture.source, target_is_directory=True)
        for path in (redirected, self.f.fixture.source):
            self.override.write_text(json.dumps({'working_dir': str(path)}))
            before = self.snapshot()
            self.assertEqual(self.call('preflight', '--config', str(self.config), '--request', str(self.override))[0], 1)
            self.assertEqual(before, self.snapshot())

    def test_preflight_export_checks_existing_output_and_evidence_without_writes(self):
        self.f.start()
        output = self.root / 'result' / 'record-kr.json'
        output.parent.mkdir(); output.write_text('keep-output')
        evidence = self.root / 'evidence'
        evidence.mkdir()
        self.override.write_text(json.dumps({'output': str(output), 'evidence_output': str(evidence)}))
        before = self.snapshot()
        code, value = self.call('preflight', '--for', 'export', '--config', str(self.config), '--request', str(self.override))
        self.assertEqual(code, 1)
        self.assertTrue({'output', 'evidence_output'} <= {c['field'] for c in value['checks'] if c['status'] == 'failed'})
        self.assertEqual(before, self.snapshot())

    def test_report_exclusive_private_hash_receipt_has_no_raw_request_or_unknown_values(self):
        reports = self.root / 'reports'; reports.mkdir()
        report = reports / 'run.json'
        request = self.root / 'request.json'
        request.write_text(json.dumps({**self.request, 'unrelated_token': 'TOP_SECRET'}))
        code, value = self.call('run', '--request', str(request), '--report', str(report))
        self.assertEqual(code, 2, value)
        receipt = json.loads(report.read_text())
        self.assertEqual(receipt['exit_code'], 2)
        self.assertIn('adapter', receipt['files'])
        self.assertEqual(len(receipt['request_sha256']), 64)
        self.assertNotIn('TOP_SECRET', report.read_text())
        self.assertEqual(stat.S_IMODE(report.stat().st_mode), 0o600)
        before = self.snapshot()
        self.assertEqual(self.call('run', '--request', str(request), '--report', str(report))[0], 1)
        self.assertEqual(before, self.snapshot())

    def test_preflight_export_accepts_valid_destinations_without_accepting_review(self):
        self.f.start()
        output = self.f.fixture.source / 'record-kr.json'
        self.override.write_text(json.dumps({'output': str(output), 'evidence_output': str(self.root/'new-evidence')}))
        before = self.snapshot()
        code, value = self.call('preflight', '--for', 'export', '--config', str(self.config), '--request', str(self.override))
        self.assertEqual(code, 0, value)
        self.assertFalse(value['completed'])
        self.assertNotIn('ready_to_export', value)
        self.assertEqual(before, self.snapshot())

    def test_preflight_lookup_needs_only_lookup_inputs_and_does_not_write(self):
        self.override.write_text(json.dumps({k: self.request[k] for k in
                                           ('master', 'master_sha256', 'factor_info', 'factor_info_sha256')}))
        before = self.snapshot()
        code, value = self.call('preflight', '--for', 'lookup', '--request', str(self.override))
        self.assertEqual(code, 0, value)
        self.assertEqual(before, self.snapshot())

    def test_save_preflight_requires_current_review_hash_without_changing_draft(self):
        result = self.f.start()
        self.assertEqual(self.preflight('save-review')[0], 1)
        data = {'review': result['review'], 'expected_review_sha256': result['review_sha256']}
        for pin, expected in ((result['review_sha256'], 0), ('0' * 64, 1), (True, 1)):
            self.override.write_text(json.dumps({**data, 'expected_review_sha256': pin}))
            before = self.snapshot()
            code, value = self.call('preflight', '--for', 'save-review', '--config', str(self.config), '--request', str(self.override))
            self.assertEqual(code, expected, value)
            self.assertEqual(before, self.snapshot())

    def test_report_refuses_input_work_symlink_and_preflight_destinations(self):
        for path in (self.f.fixture.source / 'record.json', self.f.work / 'report.json',
                     self.root / 'results' / 'report.json', self.config):
            before = self.snapshot()
            self.assertEqual(self.call('run', '--config', str(self.config), '--report', str(path))[0], 1)
            self.assertEqual(before, self.snapshot())
        reports = self.root / 'reports'; reports.mkdir()
        linked = self.root / 'linked'; linked.symlink_to(reports, target_is_directory=True)
        self.assertEqual(self.call('run', '--config', str(self.config), '--report', str(linked/'report.json'))[0], 1)
        self.assertEqual(self.call('preflight', '--config', str(self.config), '--report', str(reports/'report.json'))[0], 1)
        self.assertEqual(list(reports.iterdir()), [])

    def test_report_records_failure_and_write_failure_does_not_change_completed_operation(self):
        reports = self.root / 'reports'; reports.mkdir()
        report = reports / 'failure.json'
        self.f.work.mkdir()
        code, result = self.call('run', '--config', str(self.config), '--report', str(report))
        self.assertEqual(code, 1)
        self.assertEqual(result['stage'], 'dispatch')
        self.assertEqual(json.loads(report.read_text())['exit_code'], 1)
        summary = json.loads(report.read_text())['diagnostic']
        self.assertEqual(summary['error_type'], 'FileExistsError')
        self.assertEqual(summary['error_code'], 'dispatch_failed')
        self.assertEqual(summary['action'], result['action'])
        with patch.object(cli, 'report_value', side_effect=OSError('disk failure')), \
             patch.object(app, 'dispatch', return_value={'status': 'completed', 'completed': True}):
            code, result = self.call('export', '--config', str(self.config), '--report', str(reports/'partial.json'))
        self.assertEqual(code, 0)
        self.assertTrue(result['completed'])
        self.assertIn('report_error', result)

    def test_real_cli_subprocess_preflight_json_and_nonmutation(self):
        self.override.write_text(json.dumps({k: self.request[k] for k in
                                           ('master', 'master_sha256', 'factor_info', 'factor_info_sha256')}))
        before = self.snapshot()
        result = subprocess.run([sys.executable, str(Path(app.__file__)), 'preflight', '--for', 'lookup',
                                 '--request', str(self.override)], capture_output=True, text=True, encoding='utf-8')
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(len(result.stdout.splitlines()), 1)
        self.assertEqual(json.loads(result.stdout)['command'], 'preflight')
        self.assertEqual(before, self.snapshot())
        self.override.write_text(json.dumps(self.request))
        before = self.snapshot()
        result = subprocess.run([sys.executable, str(Path(app.__file__)), 'preflight', '--for', 'run',
                                 '--request', str(self.override)], capture_output=True, text=True, encoding='utf-8')
        self.assertEqual(result.returncode, 1)
        value = json.loads(result.stdout)
        # The subprocess retains the production pin; the synthetic model is intentionally rejected.
        self.assertEqual([c['field'] for c in value['checks'] if c['status'] == 'failed'], ['model_sha256'])
        for c in value['checks']:
            if c['field'] in cli.PINS:
                self.assertEqual(c['status'], 'passed', c)
        self.assertEqual(before, self.snapshot())


class EvidenceWorkflow(unittest.TestCase):
    def setUp(self):
        self.f = fixtures.AppAdapter()
        self.f.setUp()
        self.addCleanup(self.f.doCleanups)
        self.root = self.f.fixture.root
        self.store = self.root / "private"
        self.store.mkdir()
        self.env = {**os.environ, "UMACAPTURE_RESEARCH_ROOT": str(self.store)}
        self.archive = self.root / "source.zip"
        self.revision = "a" * 40

    def pack(self, request, name="source.zip"):
        return cli.package(app, request, self.root / name, self.revision)

    def completed(self, layout="Standard"):
        record = self.f.fixture.source / "record.json"
        value = app.exporter.read_json(record)
        value["metadata"]["record_type"] = layout
        record.write_bytes(app.exporter.encoded(value))
        started = self.f.start()
        self.assertEqual(self.f.save(started)[0], 0)
        return self.f.request

    def process(self, *args, code=0, script=None):
        proc = subprocess.run([sys.executable, "-B", str(script or cli.__file__), *args],
                              capture_output=True, env=self.env, check=False)
        self.assertEqual(proc.returncode, code, proc.stdout + proc.stderr)
        return json.loads(proc.stdout)

    def test_receipt_replay_and_interruption(self):
        request = self.completed()
        before = {p: kr.digest(p) for p in self.root.rglob("*") if p.is_file()}
        packed = self.pack(request)
        pin = packed["archive_sha256"]
        self.assertEqual({p: kr.digest(p) for p in before}, before)
        self.assertEqual(self.process("evidence-receive", "--archive", str(self.archive),
                                      "--sha256", pin)["new_sessions"], 1)
        self.assertEqual(self.process("evidence-aggregate"), packed["summary"])
        self.assertTrue(self.process("evidence-receive", "--sha256", pin)["reused"])
        self.assertEqual(self.process("evidence-aggregate"), packed["summary"])
        index = self.store / "issue-176/INDEX.md"
        content = index.read_bytes()
        index.write_bytes(content.split(b"| Verified")[0].split(b"| 20")[0])
        self.process("evidence-aggregate", code=1)
        self.process("evidence-factors", code=1)
        self.process("evidence-names", code=1)
        self.process("evidence-receive", "--sha256", pin, code=1)
        index.write_bytes(content)
        self.assertEqual(self.process("evidence-aggregate"), packed["summary"])
        self.assertEqual(self.f.inference.call_count, 1)

    def test_factor_report_repeated_pixels_and_read_only_reconciliation(self):
        self.f.inference.return_value = [("가○", .99), ("가ㅇ", .9), ("", .3)]
        packed = self.pack(self.completed())
        self.process("evidence-receive", "--archive", str(self.archive), "--sha256", packed["archive_sha256"])
        before = {p: kr.digest(p) for p in self.store.rglob("*") if p.is_file()}
        result = self.process("evidence-factors")
        self.assertEqual(result, self.process("evidence-factors"))
        self.assertEqual({p: kr.digest(p) for p in self.store.rglob("*") if p.is_file()}, before)
        cohort, = result["cohorts"]
        self.assertEqual(cohort["metrics"], packed["summary"]["cohorts"][0]["metrics"])
        factor, = cohort["factors"]
        self.assertEqual((factor["factor_group_id"], factor["master_name"], factor["occurrences"]), (1, "가○", 3))
        self.assertEqual(factor["changed_rows"], {"count": 2, "denominator": 3, "rate": 2/3})
        self.assertEqual(factor["distinct_name_pixels"], 1)
        self.assertEqual(factor["distinct_affected_pixels"], {"count": 1, "denominator": 1, "rate": 1.0})
        self.assertEqual(factor["circle_by_mark"]["○"]["missing"]["count"], 1)
        self.assertEqual(factor["circle_by_mark"]["○"]["substituted"]["count"], 1)
        self.assertEqual(factor["first_identity_changed"]["denominator"], 1)
        self.assertEqual(self.f.inference.call_count, 1)

    def test_name_report_reconciles_and_preserves_retained_evidence(self):
        self.f.inference.return_value = [("가○", .99), ("가ㅇ", .9), ("나", .3)]
        packed = self.pack(self.completed())
        self.process("evidence-receive", "--archive", str(self.archive), "--sha256", packed["archive_sha256"])
        before = {p: kr.digest(p) for p in self.store.rglob("*") if p.is_file()}
        result = self.process("evidence-names")
        self.assertEqual(result, self.process("evidence-names"))
        self.assertEqual({p: kr.digest(p) for p in self.store.rglob("*") if p.is_file()}, before)
        cohort, = result["cohorts"]
        detail = cohort.pop("name_differences")
        factor, = cohort["factors"]
        self.assertEqual(detail, factor.pop("name_differences"))
        self.assertEqual(result, self.process("evidence-factors"))
        self.assertEqual(detail["categories"]["mark_only"]["rows"]["count"], 1)
        self.assertEqual(detail["categories"]["mixed"]["rows"]["count"], 1)
        self.assertEqual(detail["categories"]["other"]["rows"]["count"], 0)
        self.assertEqual(detail["categories"]["mixed"]["distinct_pixels"]["denominator"], 1)
        self.assertEqual(self.f.inference.call_count, 1)

    def test_name_alignment_terminal_marks_and_body(self):
        for raw, reviewed, expected in (
                ("가", "가○", [("mark", "omission", "", "○")]),
                ("가ㅇ", "가○", [("mark", "substitution", "ㅇ", "○")]),
                ("가○", "가◎", [("mark", "substitution", "○", "◎")]),
                ("가◎", "가", [("mark", "insertion", "◎", "")]),
                ("나○", "가○", [("body", "substitution", "나", "가")]),
                ("나○", "가◎", [("body", "substitution", "나", "가"), ("mark", "substitution", "○", "◎")]),
                ("나ㅇ", "가○", [("body", "substitution", "나", "가"), ("mark", "substitution", "ㅇ", "○")]),
                ("가다", "가나다", [("body", "omission", "", "나")]),
                ("가나다", "가다", [("body", "insertion", "나", "")]),
                ("가○나", "가◎나", [("body", "substitution", "○", "◎")]),
                ("", "가◎", [("body", "omission", "", "가"), ("mark", "omission", "", "◎")])):
            with self.subTest(raw=raw, reviewed=reviewed):
                self.assertEqual(cli.align_names(raw, reviewed), (expected, False))

    def test_name_repetition_ambiguity_normalization_and_zero_denominators(self):
        self.assertEqual(cli.align_names("가가", "가○"), ([("mark", "substitution", "가", "○")], False))
        self.assertEqual(cli.align_names("가", "나○"),
                         ([("body", "substitution", "가", "나"), ("mark", "omission", "", "○")], True))
        self.assertEqual(cli.align_names("가가", "가"), ([("body", "insertion", "가", "")], True))
        observations = [
            ({"raw_text": raw}, {"observed_name": reviewed}, pixel)
            for raw, reviewed, pixel in (("가", "가가가", 1), ("가", "가가가", 1), ("가", "가가가", 2),
                                        (" A・가 ", "a·가", 3), ("가○", "가◎", 4))]
        result = cli.name_differences(app, observations, 4)
        self.assertEqual(result["ambiguous"]["rows"]["count"], 3)
        self.assertEqual(result["categories"]["other"]["rows"]["rate"], 3/5)
        edit = result["edits"][0]
        self.assertEqual((edit["operation"], edit["reviewed"], edit["events"]), ("omission", "가", 6))
        self.assertEqual(edit["rows"], {"count": 3, "denominator": 5, "rate": 3/5})
        self.assertEqual(edit["distinct_pixels"], {"count": 2, "denominator": 4, "rate": .5})
        self.assertEqual(cli.name_differences(app, observations[3:4], 0)["edits"], [])
        empty = cli.name_differences(app, [], 0)
        self.assertIsNone(empty["categories"]["mixed"]["rows"]["rate"])
        self.assertIsNone(empty["ambiguous"]["distinct_pixels"]["rate"])
        with self.assertRaisesRegex(ValueError, "Persistent difference mismatch"):
            cli.name_differences(app, observations, 5)

    def test_factor_report_distinct_crops_and_multiple_reviewed_factors(self):
        import cv2

        path = self.f.fixture.source / "factor.png"
        image = cv2.imread(str(path))
        image[50:60, 10:30] = 255
        cv2.imwrite(str(path), image)
        self.f.inference.return_value = [("가○", .99)] * 3
        started = self.f.start()
        review = self.f.completed_review(started)
        review["rows"][0].update(observed_name="다른", master_name="다른", app_sid=9,
                                factor_id=201, factor_group_id=2, star=1)
        self.assertEqual(self.f.save(started, review)[0], 0)
        packed = self.pack(self.f.request)
        self.process("evidence-receive", "--archive", str(self.archive), "--sha256", packed["archive_sha256"])
        unchanged, changed = self.process("evidence-factors")["cohorts"][0]["factors"]
        self.assertEqual(unchanged["distinct_name_pixels"], 2)
        self.assertEqual(unchanged["changed_rows"]["count"], 0)
        self.assertEqual(changed["first_identity_changed"]["rate"], 1.0)
        self.assertEqual(changed["star_changed"]["rate"], 1.0)
        self.assertEqual(changed["circle_by_mark"]["○"]["extra"]["count"], 1)

    def test_decoded_pixels_ignore_png_encoding_but_preserve_shape_and_content(self):
        import cv2
        import numpy as np

        image = np.zeros((8, 12, 3), dtype=np.uint8)
        def encode(pixels, level):
            return cv2.imencode(".png", pixels, [cv2.IMWRITE_PNG_COMPRESSION, level])[1].tobytes()

        original = encode(image, 0)
        other = encode(image, 9)
        self.assertNotEqual(original, other)
        self.assertEqual(cli.name_pixels(original), cli.name_pixels(other))
        self.assertNotEqual(cli.name_pixels(original), cli.name_pixels(encode(image.reshape(12, 8, 3), 0)))
        image[0, 0, 0] = 1
        self.assertNotEqual(cli.name_pixels(original), cli.name_pixels(encode(image, 0)))
        with self.assertRaises(ValueError):
            cli.name_pixels(b"invalid")

    def test_factor_report_pending_and_nonselectable_rows(self):
        self.f.inference.return_value = [("가○", .99)] * 3
        packed = self.pack(self.completed())
        sessions = {}
        pixels = {}
        cli.verify_archive(app, self.archive, packed["archive_sha256"], sessions, pixels=pixels)
        _, (rows, saved, _) = next(iter(sessions.values()))
        rows[0]["candidates"] = []
        rows[1]["candidates"][0]["app_sids"] = [0, 9]
        saved["review"]["rows"][2]["decision"] = "unreviewed"
        cohort, = cli.factor_report(app, sessions, pixels)["cohorts"]
        factor, = cohort["factors"]
        self.assertEqual(cohort["metrics"]["pending_rows"], 1)
        self.assertEqual(factor["occurrences"], 2)
        self.assertEqual(factor["empty_initial"]["count"], 1)
        self.assertEqual(factor["unselectable_first"]["count"], 1)
        self.assertEqual(factor["first_identity_changed"], {"count": 0, "denominator": 0, "rate": None})
        self.assertEqual(factor["changed_rows"]["rate"], 0.0)
        self.assertEqual(factor["distinct_affected_pixels"]["count"], 0)
        saved["review"]["owner_handoff"]["requests"] = [{"group": rows[0]["group"], "index": rows[0]["index"],
                                                        "answer": None}]
        cohort, = cli.factor_report(app, sessions, pixels)["cohorts"]
        self.assertEqual(cohort["metrics"]["pending_rows"], 2)
        self.assertEqual(cohort["factors"][0]["occurrences"], 1)
        detail = cli.factor_report(app, sessions, pixels, names=True)["cohorts"][0]["name_differences"]
        self.assertEqual(detail["categories"]["other"]["rows"]["denominator"], 1)
        self.assertEqual(detail["edits"], [])

    def test_factor_report_circle_breakdown_and_distinct_affected_pixels(self):
        observations = []
        for i, (raw, observed) in enumerate([("가", "가◎"), ("가○", "가◎"), ("가◎", "가"), ("가 ◎", "가◎")]):
            row = dict(group="self", index=i+1, raw_text=raw, star=2, candidates=[], lookup_stage="exact",
                       master_id_count=0)
            decision = dict(decision="confirmed", observed_name=observed, star=2, factor_group_id=1, master_name="가◎")
            observations.append((row, decision, i // 2))
        factor = cli.factor_metrics(app, (1, "가◎"), observations)
        self.assertEqual(factor["normalized_only"]["count"], 1)
        self.assertEqual(factor["persistent_name_changed"]["count"], 3)
        self.assertEqual(factor["distinct_persistent_pixels"]["count"], 2)
        for kind in ("missing", "substituted", "extra"):
            self.assertEqual(factor["circle_by_mark"]["◎"][kind]["rate"], .25)
            self.assertEqual(factor["circle_by_mark"]["○"][kind]["count"], 0)

    def test_crlf_and_changed_receiver(self):
        tools = self.root / "supplier"
        tools.mkdir()
        for name, path in cli.tool_paths().items():
            (tools / name).write_bytes(path.read_bytes().replace(b"\r\n", b"\n").replace(b"\n", b"\r\n"))
        with patch.object(kr, "__file__", str(tools / "kr_factor_ocr.py")), \
             patch.object(app.exporter, "__file__", str(tools / "kr_factor_export.py")), \
             patch.object(cli, "tool_paths", return_value={k: tools / k for k in cli.TOOL_NAMES}):
            request = self.completed("InheritanceOnly")
            packed = self.pack(request)
        receiver = self.root / "receiver"
        receiver.mkdir()
        for name, path in cli.tool_paths().items():
            shutil.copyfile(path, receiver / name)
        with (receiver / "kr_factor_ocr.py").open("ab") as stream:
            stream.write(b"\n# Unrelated reader update\n")
        script = receiver / "kr_factor_cli.py"
        receipt = self.process("evidence-receive", "--archive", str(self.archive),
                               "--sha256", packed["archive_sha256"], script=script)
        summary = (self.store / "issue-176" / receipt["run"] / "SUMMARY.md").read_text(encoding="utf-8")
        for name in cli.TOOL_NAMES:
            self.assertIn(kr.digest(receiver / name), summary)
        self.assertNotIn(kr.digest(tools / "kr_factor_ocr.py"), summary)
        self.assertNotIn(str(self.root), summary)
        self.assertNotIn(sys.executable, summary)
        for text in (sys.version.split()[0], sys.platform, "evidence-receive", "evidence-aggregate",
                     "Expected", "Observed", "Sessions matched: 1. Final rows: 3.", "evidence/manifest.json",
                     "evidence/source.zip", packed["archive_sha256"]):
            self.assertIn(text, summary)
        self.assertEqual(self.process("evidence-aggregate", script=receiver / "kr_factor_cli.py"), packed["summary"])

    def test_pack_rejects_parent_aliases_and_original_links(self):
        request = self.completed()
        sibling = self.root / "sibling"
        sibling.mkdir()
        for key in ("capture", "working_dir", "master"):
            target = Path(request[key])
            if key == "master":
                target = target.parent
            alias = sibling / ".." / target.name / "wrong.zip"
            self.assertRaises(ValueError, cli.package, app, request, alias, self.revision)
            self.assertFalse((target / "wrong.zip").exists())
        self.assertFalse(self.archive.exists())
        link = self.root / "linked"
        try:
            link.symlink_to(sibling, target_is_directory=True)
        except OSError:
            self.skipTest("Symlinks unavailable")
        self.assertRaises(ValueError, cli.package, app, request, link / "new.zip", self.revision)
        self.assertFalse((sibling / "new.zip").exists())
        for key in ("capture", "working_dir", "master", "factor_info", "module_version", "model"):
            target = Path(request[key])
            alias = link / ".." / target.relative_to(self.root)
            self.assertRaises(ValueError, self.pack, {**request, key: str(alias)})
            self.assertFalse(self.archive.exists())

    def overlapping_packages(self):
        request = self.completed()
        first = self.pack({"reviews": [request, request]})
        self.assertEqual(first["summary"]["sessions"], 1)
        other = self.root / "other"
        shutil.copytree(self.f.fixture.source, other)
        record = app.exporter.read_json(other / "record.json")
        record["metadata"].update(record_type="InheritanceOnly",
                                  record_id={"self": "00000000-0000-4000-8000-000000000001"})
        (other / "record.json").write_bytes(app.exporter.encoded(record))
        second = {**request, "capture": str(other), "working_dir": str(self.root / "second")}
        _, started = self.f.call("run", second)
        self.assertEqual(self.f.call("save-review", {**second, "review": self.f.completed_review(started),
                             "expected_review_sha256": started["review_sha256"]})[0], 0)
        combined = self.pack({"reviews": [request, second]}, "combined.zip")
        self.assertEqual(combined["summary"]["sessions"], 2)
        return first, combined

    def test_batch_dedup_and_distinct_receipts(self):
        first, combined = self.overlapping_packages()
        with zipfile.ZipFile(self.root / "combined.zip") as z:
            manifest = json.loads(z.read("manifest.json"))
            self.assertEqual(len({entry["files"]["model"] for entry in manifest["entries"]}), 1)
            self.assertEqual(len({entry["files"]["master"] for entry in manifest["entries"]}), 1)
        directory = self.store / "issue-176"
        with patch.object(cli, "datetime") as clock:
            clock.now.return_value.strftime.return_value = "20261229T123456Z-codex-factor-evidence-"
            a = cli.receive(app, directory, self.archive, first["archive_sha256"])
            b = cli.receive(app, directory, self.root / "combined.zip", combined["archive_sha256"])
        self.assertNotEqual(a["run"], b["run"])
        self.assertEqual(b["new_sessions"], 1)
        self.assertEqual(self.process("evidence-aggregate"), combined["summary"])
        report = self.process("evidence-factors")
        self.assertEqual(report["sessions"], 2)
        self.assertEqual({c["scope"]["layout"]: c["factors"][0]["occurrences"] for c in report["cohorts"]},
                         {"Standard": 3, "InheritanceOnly": 3})
        names = self.process("evidence-names")
        self.assertEqual(len(names["cohorts"]), 2)
        for cohort in names["cohorts"]:
            self.assertEqual(cohort["name_differences"]["categories"]["mark_only"]["rows"]["count"], 3)

    def preflight(self, *archives, code=0):
        args = ["evidence-preflight"]
        for name, pin in archives:
            args.extend(["--archive", str(self.root / name), pin])
        before = {p: kr.digest(p) if p.is_file() else None for p in self.root.rglob("*")}
        result = self.process(*args, code=code)
        self.assertEqual({p: kr.digest(p) if p.is_file() else None for p in self.root.rglob("*")}, before)
        self.assertNotIn(str(self.root), json.dumps(result))
        return result

    def test_batch_preflight_overlaps_and_repeatability(self):
        first, combined = self.overlapping_packages()
        a = ("source.zip", first["archive_sha256"])
        b = ("combined.zip", combined["archive_sha256"])
        plan = self.preflight(a, b, a)
        self.assertEqual(plan, self.preflight(a, b, a))
        self.assertEqual(plan["status"], "valid")
        self.assertEqual(plan["planned_new_sessions"], 2)
        self.assertEqual(plan["coverage"]["new"], {"sessions": 2, "rows": 6})
        self.assertEqual(plan["coverage"]["duplicate"], {"sessions": 2, "rows": 6})
        self.assertEqual(plan["packages"][1]["coverage"]["duplicate"], {"sessions": 1, "rows": 3})
        self.assertEqual(plan["packages"][2]["status"], "duplicate")
        self.assertFalse((self.store / "issue-176").exists())
        self.process("evidence-receive", "--archive", str(self.archive), "--sha256", a[1])
        plan = self.preflight(a, b)
        self.assertTrue(plan["packages"][0]["retained_archive"])
        self.assertEqual(plan["retained_sessions"], 1)
        self.assertEqual(plan["planned_new_sessions"], 1)
        self.assertEqual(plan["coverage"]["duplicate"], {"sessions": 2, "rows": 6})
        self.assertEqual(self.process("evidence-aggregate"), first["summary"])
        self.assertEqual(self.preflight(a)["planned_new_sessions"], 0)
        lock = self.store / "issue-176/.factor-evidence.lock"
        lock.mkdir()
        self.assertEqual(self.preflight(a, code=1)["status"], "blocked")
        lock.rmdir()
        (self.store / "issue-176/INDEX.md").write_text("")
        blocked = self.preflight(b, code=1)
        self.assertEqual((blocked["status"], blocked["planned_new_sessions"]), ("blocked", 0))

    def test_batch_preflight_conflict_blocks_every_package_in_both_orders(self):
        first, combined = self.overlapping_packages()
        review = self.f.call("load")[1]
        review["review"]["rows"][0]["evidence"] = "Another explicit observation"
        self.assertEqual(self.f.save(review, review["review"])[0], 0)
        changed = self.pack(self.f.request, "changed.zip")
        a = ("changed.zip", changed["archive_sha256"])
        b = ("combined.zip", combined["archive_sha256"])
        for inputs in ((a, b), (b, a)):
            plan = self.preflight(*inputs, code=1)
            self.assertEqual(plan["status"], "blocked")
            self.assertEqual(plan["planned_new_sessions"], 0)
            self.assertEqual(plan["conflicting_uuids"], 1)
            self.assertEqual(plan["coverage"]["conflicting"], {"sessions": 2, "rows": 6})
            self.assertEqual(plan["coverage"]["new"], {"sessions": 1, "rows": 3})
            self.assertEqual(plan["package_counts"]["conflicting"], 2)
        self.process("evidence-receive", "--archive", str(self.root / a[0]), "--sha256", a[1])
        plan = self.preflight(b, code=1)
        self.assertEqual(plan["coverage"]["conflicting"]["sessions"], 1)
        self.assertEqual(plan["planned_new_sessions"], 0)
        self.assertEqual(self.process("evidence-aggregate"), changed["summary"])

    def test_batch_preflight_invalid_and_incompatible_inputs_are_isolated(self):
        packed = self.pack(self.completed())
        with zipfile.ZipFile(self.archive) as archive:
            members = {n: archive.read(n) for n in archive.namelist()}
        manifest = json.loads(members["manifest.json"])
        manifest["version"] = 2
        with zipfile.ZipFile(self.root / "future.zip", "w") as archive:
            archive.writestr("manifest.json", app.exporter.encoded(manifest))
        with zipfile.ZipFile(self.root / "damaged.zip", "w") as archive:
            for name, data in members.items():
                archive.writestr(name, data + b"!" if name.startswith("objects/") else data)
        (self.root / "broken.zip").write_bytes(b"not a zip")
        inputs = [("source.zip", packed["archive_sha256"]), ("source.zip", "bad"),
                  ("source.zip", "0" * 64), ("missing.zip", "0" * 64)]
        inputs.extend((name, kr.digest(self.root / name)) for name in ("future.zip", "damaged.zip", "broken.zip"))
        result = self.preflight(*inputs, code=1)
        self.assertEqual(result["package_counts"], {"new": 1, "duplicate": 0, "conflicting": 0,
                                                    "incompatible": 1, "invalid": 5})
        self.assertEqual(result["coverage"]["new"], {"sessions": 1, "rows": 3})
        self.assertEqual(result["planned_new_sessions"], 0)
        self.assertEqual(result["packages"][4]["status"], "incompatible")
        self.assertFalse((self.store / "issue-176").exists())

    def test_batch_preflight_rejects_supplier_metric_mismatch_without_partial_coverage(self):
        self.pack(self.completed())
        with zipfile.ZipFile(self.archive) as archive:
            members = {n: archive.read(n) for n in archive.namelist()}
        manifest = json.loads(members["manifest.json"])
        manifest["summary"]["cohorts"][0]["metrics"]["final_rows"] = 2
        members["manifest.json"] = app.exporter.encoded(manifest)
        broken = self.root / "wrong-count.zip"
        with zipfile.ZipFile(broken, "w") as archive:
            for name, data in members.items():
                archive.writestr(name, data)
        result = self.preflight((broken.name, kr.digest(broken)), code=1)
        self.assertEqual(result["package_counts"]["invalid"], 1)
        self.assertEqual(result["coverage"]["new"]["sessions"], 0)
        self.assertEqual(result["planned_new_sessions"], 0)

    def test_stale_and_unanswered_reviews(self):
        initial = self.f.start()
        review = self.f.completed_review(initial)
        review["owner_handoff"]["requests"].append(self.f.fixture.owner_request(review))
        self.assertEqual(self.f.save(initial, review)[0], 2)
        self.assertRaises(ValueError, self.pack, self.f.request)
        review["bindings"]["tool_sha256"]["kr_factor_ocr.py"] = "0" * 64
        path = Path(initial["review_path"])
        path.write_bytes(app.exporter.encoded(review))
        before = path.read_bytes()
        self.assertRaises(ValueError, self.pack, self.f.request)
        self.assertEqual(path.read_bytes(), before)
        self.assertFalse(self.archive.exists())

    def test_invalid_and_conflicting_evidence(self):
        initial = self.f.start()
        self.assertRaises(ValueError, self.pack, self.f.request)
        self.assertFalse(self.archive.exists())
        self.assertEqual(self.f.save(initial)[0], 0)
        packed = self.pack(self.f.request)
        self.assertRaises(ValueError, self.pack, self.f.request)
        directory = self.store / "issue-176"
        pin = packed["archive_sha256"]
        self.assertRaises(ValueError, cli.receive, app, directory, self.archive, "0" * 64)
        self.assertFalse((directory / "INDEX.md").exists())
        cli.receive(app, directory, self.archive, pin)
        with zipfile.ZipFile(self.archive) as z:
            members = {n: z.read(n) for n in z.namelist()}
        unsafe = self.root / "unsafe.zip"
        with zipfile.ZipFile(unsafe, "w") as z:
            for name, data in members.items():
                z.writestr(name, data)
            z.writestr("../escape", b"invalid")
        self.assertRaises(ValueError, cli.receive, app, directory, unsafe, kr.digest(unsafe))
        self.assertFalse((self.root / "escape").exists())
        damaged = self.root / "damaged.zip"
        with zipfile.ZipFile(damaged, "w") as z:
            for name, data in members.items():
                z.writestr(name, data + b"!" if name == next(n for n in members if n.startswith("objects/")) else data)
        self.assertRaisesRegex(ValueError, "Member digest", cli.receive, app, directory, damaged, kr.digest(damaged))
        review = self.f.completed_review(initial)
        review["rows"][0]["evidence"] = "Different explicit evidence"
        self.assertEqual(self.f.save(self.f.call("load")[1], review)[0], 0)
        changed = self.pack(self.f.request, "changed.zip")
        self.assertRaises(ValueError, cli.receive, app, directory, self.root / "changed.zip",
                          changed["archive_sha256"])
        self.assertEqual(self.process("evidence-aggregate"), packed["summary"])


if __name__ == '__main__':
    unittest.main()

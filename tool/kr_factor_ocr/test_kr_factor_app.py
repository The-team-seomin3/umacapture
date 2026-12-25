"""App adapter contract tests. Inference and input pixels are explicitly synthetic."""
import copy
from contextlib import redirect_stdout, redirect_stderr
import io
import json
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

import kr_factor_app as app
import kr_factor_export as exporter
import kr_factor_ocr as kr
import test_kr_factor_export as fixtures


class AppAdapter(unittest.TestCase):
    def setUp(self):
        self.fixture = fixtures.VerifiedExport()
        self.fixture.setUp()
        self.addCleanup(self.fixture.doCleanups)
        f = self.fixture
        self.work = f.root / "app-run"
        self.request = {"schema_version": 1, "capture": str(f.source), "master": str(f.master),
                        "master_sha256": kr.digest(f.master), "factor_info": str(f.source / "factor_info.json"),
                        "factor_info_sha256": kr.digest(f.source / "factor_info.json"),
                        "module_version": str(f.source / "version_info.json"),
                        "model": str(f.source / "model.onnx"), "working_dir": str(self.work)}
        # Only these tests permit a synthetic model identity; production never does.
        pin = patch.object(kr, "MODEL_SHA256", kr.digest(f.source / "model.onnx"))
        pin.start()
        self.addCleanup(pin.stop)
        inference = patch.object(kr, "recognize", return_value=[("가ㅇ", .8)] * 3)
        self.inference = inference.start()
        self.addCleanup(inference.stop)
        self.before = {p: kr.digest(p) for p in f.source.iterdir()}

    def call(self, command, request=None, *, flags=()):
        path = self.fixture.root / "request.json"
        path.write_bytes(exporter.encoded(request or self.request))
        stdout, stderr = io.StringIO(), io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = app.main([command, "--request", str(path), *flags])
        lines = stdout.getvalue().splitlines()
        self.assertEqual(len(lines), 1, stdout.getvalue())
        return code, json.loads(lines[0])

    def start(self):
        code, result = self.call("run")
        self.assertEqual(code, 2, result)
        return result

    def completed_review(self, result):
        review = copy.deepcopy(result["review"])
        review["reviewer"] = "Synthetic independently checked pixel reviewer"
        review["owner_handoff"]["agent_review_complete"] = True
        review["coverage"] = {**{k: True for k in exporter.COVERAGE}, "evidence": "Synthetic coverage checked"}
        for row in review["rows"]:
            row.update(decision="confirmed", observed_name="가○", master_name="가○", star=2,
                       app_sid=0, factor_id=102, factor_group_id=1, evidence="Synthetic pixels checked")
        return review

    def save(self, result, review=None):
        request = {**self.request, "review": review or self.completed_review(result),
                   "expected_review_sha256": result["review_sha256"]}
        return self.call("save-review", request)

    def test_run_and_resume_need_review_without_accepting_candidates(self):
        result = self.start()
        self.assertEqual(result["status"], "needs_review")
        self.assertFalse(result["completed"])
        self.assertFalse(result["ready_to_export"])
        self.assertEqual([r["group"] for r in result["rows"]], list(kr.GROUPS))
        self.assertTrue(all(r["decision"] == "unreviewed" for r in result["review"]["rows"]))
        self.assertTrue(all(not r["verified"] for r in result["rows"]))
        self.assertTrue(all(Path(r["name_crop"]).is_file() and Path(r["star_crop"]).is_file()
                            for r in result["rows"]))
        self.assertEqual(self.call("load")[0], 2)
        self.assertEqual(self.call("validate-review")[0], 2)
        self.assertEqual({p: kr.digest(p) for p in self.fixture.source.iterdir()}, self.before)
        self.assertEqual(self.call("run")[0], 1)

    def test_empty_retry_is_an_unconfirmed_suggestion_across_resume_and_export(self):
        first = [("", .4), ("다른", .99), ("", .3)]
        self.inference.side_effect = [first, [("가", .97), ("", .2)]]
        code, result = self.call("run", flags=("--retry-empty-candidates",))
        self.assertEqual(code, 2, result)
        initial, nonempty, empty = result["rows"]
        self.assertEqual((initial["raw_text"], initial["score"], initial["candidates"], initial["status"]),
                         ("", .4, [], "unresolved"))
        retry = initial["retry"]
        self.assertEqual((retry["status"], retry["verified"], retry["raw_text"]), ("suggestion", False, "가"))
        self.assertEqual((retry["candidate"]["app_sids"], retry["candidate"]["factor_id"],
                          retry["candidate"]["factor_group_id"], retry["candidate"]["star"]), ([0], 102, 1, 2))
        self.assertNotIn("retry", nonempty)
        self.assertEqual((empty["retry"]["status"], empty["retry"]["candidate"]), ("empty", None))
        original, resized = [call.args[0] for call in self.inference.call_args_list]
        self.assertEqual(len(resized), 2)
        self.assertEqual(resized[0].shape[:2], tuple(x * 2 for x in original[0].shape[:2]))
        self.assertEqual(self.call("load")[1]["rows"], result["rows"])
        self.assertEqual(self.inference.call_count, 2)
        self.assertIsNone(result["review"]["rows"][0]["app_sid"])
        self.assertIsNone(result["review"]["rows"][0]["observed_name"])
        self.assertEqual(result["review"]["rows"][0]["decision"], "unreviewed")
        output = self.fixture.root / "output/record-kr.json"
        request = {**self.request, "output": str(output), "evidence_output": str(self.fixture.root / "evidence")}
        self.assertEqual(self.call("export", request)[0], 2)
        self.assertFalse(output.exists())
        self.assertEqual(self.save(result)[0], 0)
        self.assertEqual(self.call("export", request)[0], 0)
        self.assertEqual(exporter.read_json(output)["factors"]["self"], [{"id": 0, "star": 2}])
        self.assertEqual({p: kr.digest(p) for p in self.fixture.source.iterdir()}, self.before)
        draft = Path(result["review_path"])
        saved = exporter.read_json(draft)
        saved["bindings"]["tool_sha256"]["kr_factor_ocr.py"] = "0" * 64
        stale = exporter.encoded(saved)
        draft.write_bytes(stale)
        for command in ("load", "export"):
            code, blocked = self.call(command, request)
            self.assertEqual((code, blocked["reason"]), (1, "stale_review_tools"))
            self.assertEqual(draft.read_bytes(), stale)

    def test_review_diff_name_classification(self):
        counts = app.Counter()
        for raw, observed in ((" A・B ", "a·b"), ("가", "가"), ("가", "가"), ("가", "가○"),
                              ("가ㅇ", "가○"), ("가○", "가◎"), ("가◎", "가"), ("다", "가")):
            app.classify_name(counts, raw, observed)
        self.assertEqual(counts, {"normalized_only": 2, "persistent": 5, "circle_missing": 1,
                                  "circle_substituted": 2, "circle_extra": 1, "○": 2, "◎": 2})

    def test_review_diff_pinned_legacy_retry(self):
        self.inference.side_effect = [[("", .4), ("가○", .9), ("가○", .9)], [("가", .97)]]
        _, started = self.call("run", flags=("--retry-empty-candidates",))
        self.assertEqual(self.save(started)[0], 0)
        path = Path(started["diagnostics"]) / "diagnostic.json"
        review_path = Path(started["review_path"])
        review = exporter.read_json(review_path)
        del review["owner_handoff"]
        diagnostic = exporter.read_json(path)
        diagnostic["diagnostic_version"] = 1
        row = diagnostic["rows"][0]
        candidate = row["retry"]["candidate"]
        row["retry"] = dict(method="bicubic_2x", attempted=True, verified=False, completed=False,
                            status="candidates", raw_text="가", score=.97, candidates=[candidate],
                            candidate_status="candidate_only")
        diagnostic["retry_summary"] = dict(enabled=True, method="bicubic_2x", attempted_rows=1,
                                            rows_with_candidates=1, error_rows=0, verified_rows=0,
                                            elapsed_seconds=0.1)
        producer = next(k for k, retry in app.LEGACY_PRODUCERS.items() if retry)
        review["bindings"]["tool_sha256"] = {"kr_factor_ocr.py": producer,
                                             "kr_factor_export.py": app.LEGACY_EXPORTER}

        def archive():
            path.write_bytes(exporter.encoded(diagnostic))
            review["bindings"]["diagnostic_sha256"] = kr.digest(path)
            review_path.write_bytes(exporter.encoded(review))
            return {**self.request, "legacy_review_sha256": kr.digest(review_path)}

        request = archive()
        before = {p: kr.digest(p) for p in self.work.rglob("*") if p.is_file()}
        code, result = self.call("review-diff", request)
        self.assertEqual((code, result["legacy_sessions"], result["ready_sessions"]), (0, 1, 0))
        self.assertEqual(result["retry_matched"], dict(count=1, denominator=1, rate=1))
        self.assertEqual({p: kr.digest(p) for p in before}, before)
        for command in ("load", "export", "review-diff"):
            self.assertEqual(self.call(command)[0], 1)
        self.assertEqual(self.call("review-diff", {**request, "legacy_review_sha256": "0" * 64})[0], 1)
        review["rows"][1]["raw_ocr"] = "changed"
        self.assertEqual(self.call("review-diff", archive())[0], 1)
        review["rows"][1]["raw_ocr"] = diagnostic["rows"][1]["raw_text"]
        request = archive()
        path.write_bytes(path.read_bytes() + b" ")
        self.assertEqual(self.call("review-diff", request)[0], 1)
        row["retry"]["candidates"].append(diagnostic["rows"][1]["candidates"][0] | {
            "factor_id": 202, "factor_group_id": 2, "name_ko": "다른", "app_sids": [9]})
        self.assertEqual(self.call("review-diff", archive())[1]["retry_offered"]["count"], 0)
        row["retry"]["verified"] = True
        self.assertEqual(self.call("review-diff", archive())[0], 1)
        del row["retry"], diagnostic["retry_summary"]
        review["bindings"]["tool_sha256"]["kr_factor_ocr.py"] = next(
            k for k, retry in app.LEGACY_PRODUCERS.items() if not retry)
        request = archive()
        self.assertEqual(self.call("review-diff", request)[1]["retry_matched"]["rate"], None)
        self.assertEqual(self.call("review-diff", {"reviews": [request, request]})[0], 1)
        review["bindings"]["tool_sha256"]["kr_factor_ocr.py"] = "0" * 64
        self.assertEqual(self.call("review-diff", archive())[0], 1)
        self.assertEqual(self.inference.call_count, 2)

    def test_review_diff_pending_and_final_with_retry(self):
        self.inference.side_effect = [[("", .4), ("가○", .99), ("", .3)], [("가", .97), ("다른", .99)]]
        _, result = self.call("run", flags=("--retry-empty-candidates",))
        code, draft = self.call("review-diff")
        self.assertEqual((code, draft["final_rows"], draft["pending_rows"]), (0, 0, 3))
        for key in ("ocr_name_changed", "star_changed", "first_identity_changed", "empty_initial",
                    "retry_offered", "retry_matched"):
            self.assertEqual(draft[key], dict(count=0, denominator=0, rate=None))
        review = self.completed_review(result)
        review["rows"][1].update(star=1, factor_id=101)
        review["rows"][2] = result["review"]["rows"][2]
        code, partial = self.save(result, review)
        self.assertEqual(code, 2)
        _, summary = self.call("review-diff")
        self.assertEqual((summary["final_rows"], summary["pending_rows"], summary["ready_sessions"]), (2, 1, 0))
        self.assertEqual(summary["retry_matched"], dict(count=1, denominator=1, rate=1))
        review["rows"][2] = self.completed_review(result)["rows"][2]
        self.assertEqual(self.save(partial, review)[0], 0)
        (self.fixture.root / "request.json").write_bytes(exporter.encoded(self.request))
        before = {p: kr.digest(p) for p in self.fixture.root.rglob("*") if p.is_file()}
        code, summary = self.call("review-diff")
        self.assertEqual((code, summary["ready_sessions"], summary["final_rows"]), (0, 1, 3))
        self.assertEqual(summary["ocr_name_changed"], dict(count=2, denominator=3, rate=2/3))
        self.assertEqual(summary["star_changed"], dict(count=1, denominator=3, rate=1/3))
        self.assertEqual(summary["empty_initial"]["count"], 2)
        self.assertEqual(summary["first_identity_changed"], dict(count=1, denominator=1, rate=1))
        self.assertEqual(summary["retry_offered"], dict(count=2, denominator=2, rate=1))
        self.assertEqual(summary["retry_matched"], dict(count=1, denominator=2, rate=.5))
        self.assertEqual(summary["changed_factors"], [dict(factor_group_id=1, master_name="가○", rows=3)])
        self.assertEqual(self.inference.call_count, 2)
        self.assertEqual({p: kr.digest(p) for p in self.fixture.root.rglob("*") if p.is_file()}, before)
        self.assertNotIn(str(self.fixture.root), json.dumps(summary))
        self.assertEqual(self.call("review-diff", flags=("--report", str(self.fixture.root / "report")))[0], 1)
        self.assertFalse((self.fixture.root / "report").exists())

    def test_review_diff_unselectable_and_owner_pending(self):
        module = Path(self.request["factor_info"])
        factors = exporter.read_json(module)
        factors.append(dict(sid=10, gid=201))
        module.write_bytes(exporter.encoded(factors))
        self.request["factor_info_sha256"] = kr.digest(module)
        self.inference.return_value = [("가○", .99), ("다른", .99), ("", .3)]
        initial = self.start()
        review = self.completed_review(initial)
        review["owner_handoff"]["requests"].append(self.fixture.owner_request(review))
        self.assertEqual(self.save(initial, review)[0], 2)
        code, summary = self.call("review-diff")
        self.assertEqual((code, summary["pending_rows"], summary["final_rows"]), (0, 1, 2))
        self.assertEqual(summary["unselectable_first"]["count"], 1)
        self.assertEqual(summary["first_identity_changed"]["rate"], None)
        self.assertEqual(summary["retry_offered"], dict(count=0, denominator=1, rate=0))
        self.assertEqual(summary["retry_matched"]["rate"], None)

    def test_review_diff_batch_and_invalid_bindings(self):
        self.inference.return_value = [("가○", .99)] * 3
        first = self.start()
        self.assertEqual(self.save(first)[0], 0)
        other = self.fixture.root / "second"
        other.mkdir()
        for path in self.fixture.source.iterdir():
            (other / path.name).write_bytes(path.read_bytes())
        record = exporter.read_json(other / "record.json")
        record["metadata"]["record_id"]["self"] = "second"
        (other / "record.json").write_bytes(exporter.encoded(record))
        second = {**self.request, "capture": str(other), "working_dir": str(self.fixture.root / "next")}
        _, session = self.call("run", second)
        review = self.completed_review(session)
        review["rows"][0].update(observed_name="다른", master_name="다른", app_sid=9,
                                 factor_id=202, factor_group_id=2)
        self.assertEqual(self.call("save-review", {**second, "review": review,
                         "expected_review_sha256": session["review_sha256"]})[0], 0)
        batch = {"reviews": [self.request, second]}
        code, summary = self.call("review-diff", batch)
        self.assertEqual((code, summary["sessions"], summary["final_rows"]), (0, 2, 6))
        self.assertEqual(summary["first_identity_changed"], dict(count=1, denominator=6, rate=1/6))
        self.assertEqual(summary["ocr_name_changed"]["count"], 1)
        self.assertEqual(summary["star_changed"]["rate"], 0)
        self.assertEqual(summary["retry_matched"]["rate"], None)
        config = self.fixture.root / "settings.json"
        config.write_bytes(exporter.encoded(self.request))
        overrides = {"reviews": [{}, {"capture": str(other), "working_dir": second["working_dir"]}]}
        self.assertEqual(self.call("review-diff", overrides, flags=("--config", str(config))), (0, summary))
        self.assertEqual(self.call("review-diff", {"reviews": [self.request, self.request]})[0], 1)
        self.assertEqual(self.call("review-diff", {"reviews": []})[0], 1)
        review["rows"][0]["raw_ocr"] = "tampered"
        Path(session["review_path"]).write_bytes(exporter.encoded(review))
        code, rejected = self.call("review-diff", batch)
        self.assertEqual(code, 1)
        self.assertNotIn("final_rows", rejected)
        self.assertEqual(self.inference.call_count, 2)

    def test_retry_failure_preserves_baseline_and_diagnostic_pin(self):
        self.inference.side_effect = [[("", .4), ("가", .9), ("가", .9)], [(None, .8)]]
        code, result = self.call("run", flags=("--retry-empty-candidates",))
        self.assertEqual(code, 2, result)
        retry = result["rows"][0]["retry"]
        self.assertEqual(retry, {"method": "bicubic_2x", "status": "error", "verified": False})
        diagnostic = Path(result["diagnostics"]) / "diagnostic.json"
        d = exporter.read_json(diagnostic)
        d["rows"][0]["retry"] = {**retry, "verified": True}
        diagnostic.write_bytes(exporter.encoded(d))
        original = Path(result["review_path"]).read_bytes()
        self.assertEqual(self.call("load")[0], 1)
        self.assertEqual(Path(result["review_path"]).read_bytes(), original)

    def test_owner_answer_round_trip_and_locked_request_history(self):
        initial = self.start()
        review = self.completed_review(initial)
        review["rows"][0] = initial["review"]["rows"][0]
        request = self.fixture.owner_request(review)
        review["owner_handoff"]["requests"].append(request)
        code, saved = self.save(initial, review)
        self.assertEqual(code, 2, saved)
        self.assertEqual(self.call("load")[1]["review"], review)
        self.assertEqual(self.call("export")[0], 2)
        for change in ("delete", "question", "reason"):
            bad = copy.deepcopy(review)
            requests = bad["owner_handoff"]["requests"]
            if change == "delete":
                requests.clear()
            else:
                requests[0][change] = "Changed"
            self.assertEqual(self.save(saved, bad)[0], 1)
        request["answer"] = "One circle"
        self.assertEqual(self.save(initial, review)[0], 1)
        code, answered = self.save(saved, review)
        self.assertEqual(code, 2, answered)
        self.assertFalse(answered["ready_to_export"])
        self.assertEqual(self.call("load")[1]["review"], review)
        self.assertEqual(self.call("export")[0], 2)
        rewrite = copy.deepcopy(review)
        rewrite["owner_handoff"]["requests"][0]["answer"] = "Other"
        self.assertEqual(self.save(answered, rewrite)[0], 1)
        review["rows"][0] = self.completed_review(initial)["rows"][0]
        self.assertEqual(self.save(answered, review)[0], 0)

    def test_legacy_handoff_and_malformed_saved_state(self):
        initial = self.start()
        review = self.completed_review(initial)
        del review["owner_handoff"]
        path = Path(initial["review_path"])
        path.write_bytes(exporter.encoded(review))
        self.assertEqual(self.call("load")[0], 2)
        self.assertEqual(self.call("export")[0], 2)
        review["owner_handoff"] = None
        path.write_bytes(exporter.encoded(review))
        before = path.read_bytes()
        for command in ("load", "validate-review", "export"):
            self.assertEqual(self.call(command)[0], 1)
        request = {**self.request, "review": self.completed_review(initial),
                   "expected_review_sha256": kr.digest(path)}
        self.assertEqual(self.call("save-review", request)[0], 1)
        self.assertEqual(path.read_bytes(), before)

    def test_lookup_sid_zero_star_paging_and_read_only_pins(self):
        before = kr.digest(self.fixture.master)
        request = {k: self.request[k] for k in ("master", "master_sha256", "factor_info", "factor_info_sha256")}
        request.update(query=" 가 ○ ", star=2)
        code, result = self.call("lookup", request)
        self.assertEqual(code, 0, result)
        self.assertEqual(result["total"], 1)
        self.assertEqual(result["matches"][0]["app_sids"], [0])
        self.assertTrue(result["matches"][0]["selectable"])
        self.assertEqual(result["matches"][0]["factor_id"], 102)
        self.assertEqual(kr.digest(self.fixture.master), before)
        self.assertEqual(self.call("lookup", {**request, "query": "가"})[1]["total"], 1)
        self.assertEqual(self.call("lookup", {**request, "query": " ○ "})[1]["total"], 0)
        self.assertEqual(self.call("lookup", {**request, "query": "", "limit": 1, "offset": 1})[1]["total"], 2)
        self.assertEqual(self.call("lookup", {**request, "query": "", "star": None})[1]["total"], 5)
        self.assertEqual(self.call("lookup", {**request, "factor_info_sha256": "0" * 64})[0], 1)
        self.assertEqual(self.call("lookup", {**request, "master_sha256": "0" * 64})[0], 1)
        self.assertEqual(self.call("lookup", {**request, "star": 0})[0], 1)
        self.assertEqual(self.call("lookup", {**request, "limit": 201})[0], 1)

    def test_partial_save_and_coverage_cannot_export(self):
        result = self.start()
        review = self.completed_review(result)
        review["rows"][1] = result["review"]["rows"][1]
        code, partial = self.save(result, review)
        self.assertEqual(code, 2, partial)
        self.assertNotEqual(result["review_sha256"], partial["review_sha256"])
        output = self.fixture.root / "output/record-kr.json"
        request = {**self.request, "output": str(output), "evidence_output": str(self.fixture.root / "evidence")}
        self.assertEqual(self.call("export", request)[0], 2)
        self.assertFalse(output.exists())
        review = self.completed_review(partial)
        review["coverage"]["complete_capture"] = False
        self.assertEqual(self.save(partial, review)[0], 2)
        self.assertEqual(self.call("export", request)[0], 2)

    def test_resume_explicit_decisions_and_compare_to_original_recommendation(self):
        self.inference.return_value = [("가", .99)] * 3
        result = self.start()
        diagnostic = Path(result["diagnostics"]) / "diagnostic.json"
        original = diagnostic.read_bytes()
        proposals = [r["candidates"] for r in result["rows"]]
        self.assertTrue(all(r["lookup_stage"] == "exact" and r["master_id_count"] == 1
                            for r in result["rows"]))
        self.assertTrue(all(r["decision"] == "unreviewed" for r in result["review"]["rows"]))
        review = self.completed_review(result)
        review["rows"][1].update(observed_name="다른", master_name="다른", app_sid=9,
                                 factor_id=202, factor_group_id=2)
        review["rows"][2] = result["review"]["rows"][2]
        output = self.fixture.root / "output/record-kr.json"
        evidence = self.fixture.root / "comparison"
        request = {**self.request, "output": str(output), "evidence_output": str(evidence)}
        with patch.object(kr.Resolver, "recommendation", side_effect=AssertionError("Do not recompute proposals")):
            code, pending = self.save(result, review)
            self.assertEqual(code, 2, pending)
            code, reopened = self.call("load")
            self.assertEqual(code, 2, reopened)
            self.assertEqual(reopened["review"], review)
            self.assertEqual([r["candidates"] for r in reopened["rows"]], proposals)
            self.assertEqual(self.call("export", request)[0], 2)
            self.assertFalse(output.exists())
            self.assertFalse(evidence.exists())
            review["rows"][2] = self.completed_review(result)["rows"][2]
            self.assertEqual(self.save(reopened, review)[0], 0)
            self.assertEqual(self.call("export", request)[0], 0)
        self.assertEqual(diagnostic.read_bytes(), original)
        rows = exporter.read_json(evidence / "comparison.json")["rows"]
        comparisons = [r["recommendation_comparison"] for r in rows]
        self.assertEqual([r["initial_candidate"]["factor_id"] for r in comparisons], [102, 102, 102])
        self.assertEqual([r["identity_outcome"] for r in comparisons],
                         ["same_identity", "changed_identity", "same_identity"])
        self.assertTrue(all(r["ocr_spelling_changed"] for r in comparisons))
        self.assertEqual([r["status"] for r in rows], ["corrected", "matched", "corrected"])

    def test_stale_tool_binding_reports_preservation(self):
        result = self.start()
        draft = Path(result["review_path"])
        stale = result["review"]
        stale["bindings"]["tool_sha256"]["kr_factor_ocr.py"] = "0" * 64
        draft.write_bytes(exporter.encoded(stale))
        original = draft.read_bytes()
        code, response = self.call("load")
        self.assertEqual(code, 1, response)
        self.assertEqual(response["reason"], "stale_review_tools")
        self.assertIn("Stale review tool bindings", str(response))
        self.assertEqual(draft.read_bytes(), original)

    def test_draft_hash_races_and_owned_lock_preserve_saved_review(self):
        result = self.start()
        code, updated = self.save(result)
        self.assertEqual(code, 0, updated)
        before = Path(updated["review_path"]).read_bytes()
        self.assertEqual(self.save(result)[0], 1)
        self.assertEqual(Path(updated["review_path"]).read_bytes(), before)
        lock = self.work / ".review.json.lock"
        lock.write_text("another-writer", encoding="ascii")
        self.assertEqual(self.save(updated)[0], 1)
        self.assertEqual(lock.read_text(encoding="ascii"), "another-writer")
        self.assertEqual(Path(updated["review_path"]).read_bytes(), before)

    def test_immutable_context_and_invalid_identity_edits_are_rejected(self):
        result = self.start()
        before = Path(result["review_path"]).read_bytes()
        for mode in ("binding", "order", "raw_ocr", "baseline", "star", "sid", "namespace", "reason"):
            review = self.completed_review(result)
            if mode == "binding": review["bindings"]["model_sha256"] = "0" * 64
            elif mode == "order": review["rows"].reverse()
            elif mode == "raw_ocr": review["rows"][0]["raw_ocr"] = "edited OCR"
            elif mode == "baseline": review["rows"][0]["baseline_sid"] = 0
            elif mode == "star": review["rows"][0]["star"] = 4
            elif mode == "sid": review["rows"][0]["app_sid"] = 1
            elif mode == "namespace": review["rows"][0]["factor_group_id"] = 102
            elif mode == "reason": review["rows"][0]["observed_name"] = "가·○"
            with self.subTest(mode=mode):
                self.assertEqual(self.save(result, review)[0], 1)
                self.assertEqual(Path(result["review_path"]).read_bytes(), before)

    def test_manual_master_selection_succeeds_with_empty_ocr_candidates(self):
        self.inference.return_value = [("", .0)] * 3
        result = self.start()
        self.assertTrue(all(not r["candidates"] for r in result["rows"]))
        code, ready = self.save(result)
        self.assertEqual(code, 0, ready)
        self.assertTrue(ready["ready_to_export"])
        self.assertFalse(ready["completed"])
        self.assertEqual(self.call("validate-review")[0], 0)
        output = self.fixture.root / "output/record-kr.json"
        evidence = self.fixture.root / "comparison"
        request = {**self.request, "output": str(output), "evidence_output": str(evidence)}
        self.assertEqual(self.call("export", request)[0], 0)
        rows = exporter.read_json(evidence / "comparison.json")["rows"]
        self.assertTrue(all(r["recommendation_comparison"]["identity_outcome"] == "no_initial_candidate"
                            for r in rows))

    def test_export_full_shape_failure_replacement_guard_and_protected_inputs(self):
        result = self.start()
        self.assertEqual(self.save(result)[0], 0)
        output, evidence = self.fixture.root / "output/record-kr.json", self.fixture.root / "evidence"
        request = {**self.request, "output": str(output), "evidence_output": str(evidence)}
        code, exported = self.call("export", request)
        self.assertEqual(code, 0, exported)
        self.assertEqual(exported["status"], "completed")
        self.assertTrue(exported["completed"])
        derived = exporter.read_json(output)
        exporter.validate_allowed_changes(self.fixture.record, derived)
        self.assertEqual(derived["factors"], {g: [{"id": 0, "star": 2}] for g in kr.GROUPS})
        self.assertEqual(exported["output_sha256"], kr.digest(output))
        before = output.read_bytes()
        again = {**request, "evidence_output": str(self.fixture.root / "evidence2")}
        self.assertEqual(self.call("export", again)[0], 1)
        self.assertEqual(self.call("export", {**again, "replace_sha256": "0" * 64})[0], 1)
        self.assertEqual(output.read_bytes(), before)
        self.assertEqual({p: kr.digest(p) for p in self.fixture.source.iterdir()}, self.before)
        bad = {**again, "output": str(self.fixture.source / "record.json")}
        self.assertEqual(self.call("export", bad)[0], 1)
        # Explicit matching replacement pin is the only supported replacement route.
        self.assertEqual(self.call("export", {**again, "replace_sha256": kr.digest(output)})[0], 0)

    def test_stale_sources_and_wrong_model_never_return_success(self):
        result = self.start()
        source = self.fixture.source / "factor.png"
        source.write_bytes(source.read_bytes() + b"changed")
        self.assertEqual(self.call("load")[0], 1)
        self.assertEqual(self.save(result)[0], 1)
        self.assertEqual(self.call("lookup", {**self.request, "schema_version": True})[0], 1)
        self.assertEqual(self.call("load", {**self.request, "model": str(source)})[0], 1)

    def test_exclusive_run_collision_preserves_saved_session(self):
        self.start()
        before = {p: kr.digest(p) for p in self.work.rglob("*") if p.is_file()}
        code, response = self.call("run")
        self.assertEqual((code, response["reason"]), (1, "working_dir_exists"))
        self.assertEqual({p: kr.digest(p) for p in self.work.rglob("*") if p.is_file()}, before)
        self.assertEqual(self.call("load")[0], 2)

    def test_run_refuses_inputs_existing_work_and_relative_paths(self):
        self.assertEqual(self.call("run", {**self.request, "working_dir": str(self.fixture.source)})[0], 1)
        self.assertEqual(self.call("run", {**self.request, "working_dir": "relative-run"})[0], 1)
        self.assertEqual(self.call("run", {**self.request, "factor_info_sha256": "x"})[0], 1)
        self.assertEqual({p: kr.digest(p) for p in self.fixture.source.iterdir()}, self.before)

    def test_cli_malformed_requests_have_one_json_error_line(self):
        script = Path(app.__file__)
        for content in ('{"schema_version":1,"schema_version":1}', '{"value":NaN}', '[1]', '{bad'):
            path = self.fixture.root / "malformed.json"
            path.write_text(content, encoding="utf-8")
            process = subprocess.run([sys.executable, "-B", str(script), "lookup", "--request", str(path)],
                                     capture_output=True, text=True, encoding="utf-8")
            self.assertEqual(process.returncode, 1)
            self.assertEqual(len(process.stdout.splitlines()), 1)
            self.assertEqual(json.loads(process.stdout)["status"], "error")


if __name__ == "__main__":
    unittest.main()

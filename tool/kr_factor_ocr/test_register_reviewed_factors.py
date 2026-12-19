"""Registration integration with the real adapter and handoff; inference is synthetic."""
import argparse
import copy
import json
from pathlib import Path
import shutil
import subprocess
import sys
import unittest
from unittest.mock import patch

import kr_factor_export as exporter
import register_reviewed_factors as register
import test_kr_factor_app as fixture
import test_kr_capture_handoff as handoff_fixture


def dispose_archive(root, capture, keep_images, *, package_key=None):
    """Synthetic archive disposition following the agreed App proof schema."""
    source = register.hashes(capture, register.SOURCE_FILES)
    archived = capture.parent.parent / "archive" / capture.name
    archived.parent.mkdir(exist_ok=True)
    capture.rename(archived)
    (archived / "prediction.json").unlink()
    (archived / "factor.png").unlink()
    if keep_images:
        (archived / "factor.json").write_bytes(b'{"rescaled":true}')
        (archived / "factor.jpg").write_bytes(b"synthetic retained JPEG bytes")
    else:
        (archived / "factor.json").unlink()
    proof = {"version": 1, "record_id": archived.name, "source_sha256": source,
             "retained_sha256": register.retained_hashes(archived),
             "package_source_sha256": package_key}
    path = root / "kr-results" / "reviewed-factors" / ("archive-" + register.key_for(archived.name) + ".json")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(exporter.encoded(proof))
    return archived, path, proof


class Registration(unittest.TestCase):
    def setUp(self):
        self.adapter = fixture.AppAdapter()
        self.adapter.setUp()
        self.addCleanup(self.adapter.doCleanups)
        self.root = self.adapter.fixture.root / "library"
        self.modules = self.root / "modules"
        self.modules.mkdir(parents=True)
        for name in register.MODULE_FILES:
            shutil.copyfile(self.adapter.fixture.source / name, self.modules / name)

    def completed(self, layout, record_id, sid=0, capture=None):
        source = self.adapter.fixture.source
        if capture is None:
            capture = self.root / "storage" / "chara_detail" / "active" / record_id
            capture.mkdir(parents=True)
            for name in register.SOURCE_FILES:
                shutil.copyfile(source / name, capture / name)
            record = exporter.read_json(capture / "record.json")
            record["metadata"].update(record_type=layout, format_version="2.0.0")
            record["metadata"]["record_id"]["self"] = record_id
            (capture / "record.json").write_bytes(exporter.encoded(record))
        work = self.adapter.fixture.root / f"run-{record_id}-{sid}"
        self.adapter.request.update(capture=str(capture), working_dir=str(work))
        original = {name: (capture / name).read_bytes() for name in register.SOURCE_FILES}
        result = self.adapter.start()
        review = self.adapter.completed_review(result)
        if sid == 9:
            for row in review["rows"]:
                row.update(observed_name="다른", master_name="다른", app_sid=9,
                           factor_id=202, factor_group_id=2)
        self.assertEqual(self.adapter.save(result, review)[0], 0)
        output = work / "result" / "record-kr.json"
        evidence = work / "export-evidence"
        code, result = self.adapter.call("export", {**self.adapter.request,
            "output": str(output), "evidence_output": str(evidence)})
        self.assertEqual(code, 0, result)
        self.assertEqual({name: (capture / name).read_bytes() for name in register.SOURCE_FILES}, original)
        return argparse.Namespace(root=self.root, capture=capture, review=work / "review.json",
                                  output=output, receipt=evidence / "comparison.json",
                                  package=None, package_sha256=None, replace_sha256=None)

    def target(self, args):
        return self.root / "kr-results" / "reviewed-factors" / (register.key_for(args.capture.name) + ".json")

    def test_cli_registration_both_layouts_and_archive_reuse(self):
        for layout in ("Standard", "InheritanceOnly"):
            with self.subTest(layout=layout):
                args = self.completed(layout, layout)
                cmd = [sys.executable, "-B", str(Path(register.__file__)), "--root", str(args.root),
                       "--capture", str(args.capture), "--review", str(args.review),
                       "--output", str(args.output), "--receipt", str(args.receipt)]
                ran = subprocess.run(cmd, check=True, capture_output=True, text=True)
                result = json.loads(ran.stdout)
                target = self.target(args)
                value = exporter.read_json(target)
                self.assertEqual(result["registration_sha256"], register.digest(target.read_bytes()))
                self.assertEqual(value["record_type"], layout)
                self.assertEqual(value["factors"], {g: [{"id": 0, "star": 2}] for g in register.GROUPS})
                self.assertEqual(value["source_sha256"], register.hashes(args.capture, register.SOURCE_FILES))
                self.assertEqual(value["module_sha256"], register.hashes(self.modules, register.MODULE_FILES))
                self.assertEqual(value["output_sha256"], register.digest(args.output.read_bytes()))
                self.assertEqual(value["review_sha256"], register.digest(args.review.read_bytes()))
                self.assertTrue(all(row[0]["id"] == 9 for row in
                    exporter.read_json(args.capture / "record.json")["factors"].values()))
                # There is no shelf in the key or source pins.
                archived = args.capture.parent.parent / "archive" / layout
                archived.parent.mkdir(exist_ok=True)
                args.capture.rename(archived)
                args.capture = archived
                self.assertEqual(register.registration(args), result)

    def test_archive_disposition_both_layouts_and_image_options(self):
        for layout in ("Standard", "InheritanceOnly"):
            for keep in (False, True):
                with self.subTest(layout=layout, keep_images=keep):
                    args = self.completed(layout, f"{layout}-{keep}")
                    original = (args.capture / "record.json").read_bytes()
                    # Exercise both registering before archive and first registering afterward.
                    previous = register.registration(args) if keep else None
                    args.capture, _, proof = dispose_archive(self.root, args.capture, keep)
                    result = register.registration(args)
                    if previous is not None:
                        self.assertEqual(result, previous)
                    value = exporter.read_json(self.target(args))
                    self.assertEqual(value["source_sha256"], proof["source_sha256"])
                    self.assertEqual(value["factors"],
                                     {g: [{"id": 0, "star": 2}] for g in register.GROUPS})
                    self.assertEqual((args.capture / "record.json").read_bytes(), original)

    def test_archive_proof_fail_closed(self):
        args = self.completed("InheritanceOnly", "disposed")
        args.capture, path, proof = dispose_archive(self.root, args.capture, True)
        saved = path.read_bytes()
        target = self.target(args)
        path.unlink()
        with self.assertRaisesRegex(ValueError, "disposition proof required"):
            register.registration(args)
        path.write_bytes(saved)
        for key, invalid in (
            ("version", True), ("record_id", "foreign"),
            ("source_sha256", {**proof["source_sha256"], "factor.png": "0" * 64}),
            ("retained_sha256", {**proof["retained_sha256"], "factor.jpg": None}),
            ("retained_sha256", {k: v for k, v in proof["retained_sha256"].items() if k != "factor.jpg"}),
            ("retained_sha256", {**proof["retained_sha256"], "record.json": "0" * 64}),
            ("package_source_sha256", "invalid"),
        ):
            with self.subTest(key=key, invalid=invalid):
                path.write_bytes(exporter.encoded({**proof, key: invalid}))
                with self.assertRaises(ValueError):
                    register.registration(args)
                self.assertFalse(target.exists())
        path.write_bytes(saved)
        result = register.registration(args)
        registered = target.read_bytes()
        # Stale retained file or an unexpected file where null was attested.
        for name in ("factor.jpg", "record.json", "prediction.json", "factor.png"):
            p = args.capture / name
            old = p.read_bytes() if p.exists() else None
            p.write_bytes(b"changed")
            try:
                with self.assertRaisesRegex(ValueError, "Retained archive bytes"):
                    register.registration(args)
                self.assertEqual(target.read_bytes(), registered)
            finally:
                if old is None:
                    p.unlink()
                else:
                    p.write_bytes(old)
        self.assertEqual(register.registration(args), result)
        project = register.factor_projection

        def changed_proof(*values):
            projected = project(*values)
            path.write_bytes(saved + b"\n")
            return projected

        with patch.object(register, "factor_projection", side_effect=changed_proof):
            with self.assertRaisesRegex(ValueError, "Source or module changed"):
                register.registration(args)
        self.assertEqual(target.read_bytes(), registered)
        path.write_bytes(saved)
        # An archive proof cannot legitimize a disposed active input.
        active = args.capture.parent.parent / "active" / args.capture.name
        args.capture.rename(active)
        args.capture = active
        with self.assertRaises(OSError):
            register.registration(args)
        self.assertEqual(target.read_bytes(), registered)

    def test_conflict_requires_exact_pin_and_preserves_supplier_results(self):
        first = self.completed("Standard", "record")
        previous = register.registration(first)["registration_sha256"]
        target = self.target(first)
        initial = target.read_bytes()
        second = self.completed("Standard", "record", sid=9, capture=first.capture)
        self.assertNotEqual(first.output.read_bytes(), second.output.read_bytes())
        with self.assertRaisesRegex(ValueError, "Conflicting"):
            register.registration(second)
        second.replace_sha256 = "0" * 64
        with self.assertRaisesRegex(ValueError, "Conflicting"):
            register.registration(second)
        self.assertEqual(target.read_bytes(), initial)
        second.replace_sha256 = previous
        self.assertNotEqual(register.registration(second)["registration_sha256"], previous)
        self.assertEqual(exporter.read_json(target)["factors"],
                         {g: [{"id": 9, "star": 2}] for g in register.GROUPS})
        self.assertTrue(first.output.exists() and second.output.exists())

    def test_bad_source_module_output_review_and_incomplete_receipt_fail(self):
        args = self.completed("Standard", "bad")
        original = register.registration(args)
        target = self.target(args)
        before = target.read_bytes()
        for path in (args.capture / "factor.png", self.modules / "factor_info.json", args.output, args.review):
            raw = path.read_bytes()
            try:
                path.write_bytes(raw + b"\n")
                with self.assertRaises(ValueError):
                    register.registration(args)
            finally:
                path.write_bytes(raw)
            self.assertEqual(target.read_bytes(), before)
        receipt = exporter.read_json(args.receipt)
        raw = args.receipt.read_bytes()
        try:
            receipt["comparison_counts"]["unresolved"] = 1
            args.receipt.write_bytes(exporter.encoded(receipt))
            with self.assertRaisesRegex(ValueError, "Incomplete"):
                register.registration(args)
        finally:
            args.receipt.write_bytes(raw)
        self.assertEqual(register.registration(args), original)

    def test_projection_keeps_repeated_ordered_rows_and_rejects_one_based_mismatch(self):
        args = self.completed("Standard", "sequence")
        original = exporter.read_json(args.capture / "record.json")
        derived = exporter.read_json(args.output)
        review = exporter.read_json(args.review)
        original["factors"]["self"] *= 3
        derived["factors"]["self"] = [{"id": 0, "star": 2}, {"id": 9, "star": 1}, {"id": 0, "star": 2}]
        review["rows"][1:1] = [
            {**review["rows"][0], "index": 2, "app_sid": 9, "star": 1},
            {**review["rows"][0], "index": 3},
        ]
        self.assertEqual(register.factor_projection(original, exporter.encoded(derived), review), derived["factors"])
        review["rows"][1]["index"] = 1
        with self.assertRaisesRegex(ValueError, "sequence differ"):
            register.factor_projection(original, exporter.encoded(derived), review)

    def test_completed_legacy_receipt_only_with_exact_original_review(self):
        # Simulate the prior exported receipt schema before owner_handoff existed.
        # The new path trusts the historical supplier's completed publication.
        args = self.completed("Standard", "legacy")
        review = exporter.read_json(args.review)
        del review["owner_handoff"]
        args.review.write_bytes(exporter.encoded(review))
        receipt = exporter.read_json(args.receipt)
        receipt["review_sha256"] = register.digest(args.review.read_bytes())
        args.receipt.write_bytes(exporter.encoded(receipt))
        self.assertEqual(register.registration(args)["status"], "registered")
        args.review.write_bytes(exporter.encoded({**review, "reviewer": "different"}))
        with self.assertRaisesRegex(ValueError, "review digest mismatch"):
            register.registration(args)

    def test_no_draft_or_foreign_record_registration(self):
        first = self.completed("Standard", "first")
        second = self.completed("InheritanceOnly", "second")
        draft = copy.copy(second)
        draft.output = first.output
        draft.receipt = first.receipt
        draft.review = first.review
        with self.assertRaisesRegex(ValueError, "binding mismatch"):
            register.registration(draft)
        self.assertFalse(self.target(second).exists())
        draft.output = second.capture / "record-kr.json"
        with self.assertRaises(OSError):
            register.registration(draft)


class PackageRegistration(unittest.TestCase):
    def test_actual_existing_inheritance_package_and_exact_review(self):
        h = handoff_fixture.Handoff()
        h.setUp()
        self.addCleanup(h.doCleanups)
        root = h.root / "library"
        modules = root / "modules"
        modules.mkdir(parents=True)
        for name in register.MODULE_FILES:
            shutil.copyfile(h.adapter.fixture.source / name, modules / name)
        capture = root / "storage" / "chara_detail" / "active" / "inheritance"
        capture.parent.mkdir(parents=True)
        shutil.copytree(h.source, capture)
        record = exporter.read_json(capture / "record.json")
        record["metadata"].update(record_type="InheritanceOnly", format_version="2.0.0")
        record["metadata"]["record_id"]["self"] = capture.name
        (capture / "record.json").write_bytes(exporter.encoded(record))
        h.source = capture
        h.active = capture.parent
        h.plan["active"] = str(h.active)
        h.source_key, = h.call("discover")["captures"]
        h.plan["sources"] = [h.source_key]
        h.review()
        package = h.call("package")
        args = argparse.Namespace(root=root, capture=capture,
            review=Path(h.adapter.request["working_dir"]) / "review.json",
            package=Path(package["archive"]), package_sha256=package["sha256"],
            output=None, receipt=None, replace_sha256=None)
        inputs = {p: p.read_bytes() for p in capture.iterdir()}
        self.assertEqual(register.registration(args)["status"], "registered")
        target = root / "kr-results" / "reviewed-factors" / (register.key_for(capture.name) + ".json")
        value = exporter.read_json(target)
        self.assertEqual(value["supplier_kind"], "handoff_package")
        self.assertEqual(value["record_type"], "InheritanceOnly")
        self.assertEqual(value["factors"], {g: [{"id": 0, "star": 2}] for g in register.GROUPS})
        self.assertEqual({p: p.read_bytes() for p in capture.iterdir()}, inputs)
        before = target.read_bytes()
        package_source = register.source_key(capture)
        args.capture, proof_path, proof = dispose_archive(root, capture, False, package_key=package_source)
        self.assertEqual(register.registration(args)["status"], "registered")
        self.assertEqual(target.read_bytes(), before)
        for invalid in (None, "0" * 64):
            proof_path.write_bytes(exporter.encoded({**proof, "package_source_sha256": invalid}))
            with self.assertRaises(ValueError):
                register.registration(args)
            self.assertEqual(target.read_bytes(), before)
        proof_path.write_bytes(exporter.encoded(proof))
        args.package_sha256 = "0" * 64
        with self.assertRaisesRegex(ValueError, "Package digest mismatch"):
            register.registration(args)
        self.assertEqual(target.read_bytes(), before)


if __name__ == "__main__":
    unittest.main()

"""Offline integration with the existing synthetic factor adapter fixture."""
from contextlib import closing, redirect_stdout
import io
import json
import os
import subprocess
from pathlib import Path
import sqlite3
import unittest
from unittest.mock import patch
import zipfile

from tool.kr_capture_handoff import __main__ as cli
from tool.kr_capture_handoff.identity import archive
import test_kr_factor_app as fixtures


class Handoff(unittest.TestCase):
    def setUp(self):
        self.adapter = fixtures.AppAdapter()
        self.adapter.setUp()
        self.addCleanup(self.adapter.doCleanups)
        f = self.adapter.fixture
        self.root = f.root
        self.active = f.root / "active"
        self.active.mkdir()
        self.source = self.active / "capture"
        self.source.mkdir()
        for name in cli.FILES:
            original = f.source / name
            (self.source / name).write_bytes(original.read_bytes() if original.exists() else b"fixture")
        record = f.record
        record["metadata"]["format_version"] = "2.0.0"
        (self.source / "record.json").write_bytes(cli.encode(record))
        self.state = f.root / "private"
        self.state.mkdir()
        self.path = f.root / "plan.json"
        config = f.root / "config.json"
        config.write_bytes(cli.encode(self.adapter.request))
        self.plan = dict(active=str(self.active), state=str(self.state), config=str(config),
                         delivery_mode="factor_identity_only", factor_identity_only_reason="fixture limited use")
        # Runtime packages are checked separately by the adapter suite.
        preflight = patch.dict(cli.app.cli.PINS, {}, clear=True)
        preflight.start()
        self.addCleanup(preflight.stop)
        self.source_key, = self.call("discover")["captures"]
        self.plan["sources"] = [self.source_key]

    def call(self, command, expected=0, *flags):
        self.path.write_bytes(cli.encode(self.plan))
        stream = io.StringIO()
        with redirect_stdout(stream):
            code = cli.main([command, "--plan", str(self.path), *flags])
        self.assertEqual(expected, code, stream.getvalue()[:400])
        return json.loads(stream.getvalue())

    def review(self):
        pending = self.call("run", 2)
        session = pending["sessions"][self.source_key]
        self.assertFalse(session["ready"])
        self.adapter.request.update(capture=str(self.source), working_dir=session["working_dir"])
        code, result = self.adapter.call("load")
        self.assertEqual(code, 2)
        self.assertEqual(self.adapter.save(result)[0], 0)
        current = self.call("run", 2)
        self.assertEqual(current["stage"], "identity_pending")
        record = self.adapter.fixture.record
        pos = record["trainee"]["card"]
        cards = self.root / "cards.json"
        cards.write_bytes(cli.encode([{"gid": 10}] * (pos + 1)))
        db = self.root / (self.source_key + ".db")
        with closing(sqlite3.connect(db)) as conn:
            conn.executescript("""
                CREATE TABLE master_snapshot(sqlite_schema_version,source_region);
                INSERT INTO master_snapshot VALUES(2,'KR');
                CREATE TABLE character_card(card_id, chara_id);
                CREATE TABLE character(chara_id, name_ko);
                CREATE TABLE card_profile(card_id, outfit_name_ko);
                INSERT INTO character_card VALUES(10,1);
                INSERT INTO character VALUES(1,'hero');
                INSERT INTO card_profile VALUES(10,'outfit');
            """)
        self.row = dict(position=pos, basis="reviewed header", character_name_ko="hero",
                        outfit_name_ko="outfit", record_sha256=current["record_sha256"][self.source_key])
        self.plan.update(card_list=str(cards), card_list_sha256=cli.sha256(cards.read_bytes()),
                         lookup=str(db), lookup_sha256=cli.sha256(db.read_bytes()),
                         observations={self.source_key: self.row},
                         provenance=dict(mode="owner", approval="fixture only", basis="pixel review",
                                         batch=current["batch"],
                                         recognizer_version=record["metadata"]["recognizer_version"]))

    def test_full_roundtrip(self):
        self.review()
        calls = self.adapter.inference.call_count
        verified = self.call("verify")
        self.assertFalse(list(self.state.glob("*/handoff.zip")))
        result = self.call("package")
        self.assertEqual(result["sha256"], verified["sha256"])
        self.assertEqual(self.call("run")["stage"], "factor_identity_ready")
        self.assertEqual(self.adapter.inference.call_count, calls)
        with zipfile.ZipFile(result["archive"]) as z:
            self.assertEqual(len(z.namelist()), 5)
            receipt = json.loads(z.read("owner-identity-receipt.json"))
            self.assertEqual(receipt["entries"][0]["sid_zero"], 3)
            with zipfile.ZipFile(io.BytesIO(z.read("records.zip"))) as inner:
                raw = inner.read("capture-01/record-kr.json")
                self.assertEqual(self.row["record_sha256"], cli.sha256(raw))
                self.assertEqual(json.loads(raw)["metadata"]["region"], "KR")
        self.assertEqual(self.call("discover")["captures"][self.source_key]["packaged_in"], result["batch"])
        flags = ["--sha256", result["sha256"], "--evidence", "test receipt", "--stage"]
        self.call("record", 1, *flags, "delivered")
        for stage in cli.STAGES[1:]:
            expected = 2 if stage.endswith("_pending") else 0
            self.call("record", expected, *flags, stage)
            self.assertEqual(self.call("status", expected)["stage"], stage)
        self.call("record", 1, *flags, "completed")

    def test_binding_index_legacy_conflict_and_tamper(self):
        self.review()
        package = Path(self.call("package")["archive"])
        with zipfile.ZipFile(package) as outer:
            files = {name: outer.read(name) for name in outer.namelist()}
        receipt = json.loads(files["owner-identity-receipt.json"])
        entry, = receipt["entries"]
        original = dict(entry)

        def pinned(path):
            return dict(path=str(path), sha256=cli.sha256(path.read_bytes()))

        retained = self.root / "retained.zip"
        retained.write_bytes(package.read_bytes())
        self.plan = dict(captures=[str(self.source)], packages=[pinned(package), pinned(retained)])
        expected = dict(source_sha256=self.source_key, capture_key=entry["capture_key"],
                        package_batch=receipt["batch"])
        self.assertEqual(self.call("binding-index"), dict(schema_version=1, bindings=[expected], conflicts=[]))

        del entry["source_sha256"]
        files["owner-identity-receipt.json"] = cli.encode(receipt)
        retained.write_bytes(archive(files))
        self.plan["packages"] = [pinned(retained)]
        self.assertEqual(self.call("binding-index")["bindings"], [])

        entry.update(original)
        with zipfile.ZipFile(io.BytesIO(files["records.zip"])) as inner:
            name, = inner.namelist()
            changed_record = inner.read(name) + b" "
        files["records.zip"] = archive({name: changed_record})
        receipt["records_sha256"] = cli.sha256(files["records.zip"])
        files["owner-identity-receipt.json"] = cli.encode(receipt)
        retained.write_bytes(archive(files))
        self.plan["packages"] = [pinned(retained)]
        self.assertIn("record pin", self.call("binding-index", 1)["reason"])
        entry["capture_key"] = "sha256:" + cli.sha256(changed_record)
        files["owner-identity-receipt.json"] = cli.encode(receipt)
        retained.write_bytes(archive(files))
        self.assertIn("Package digest mismatch", self.call("binding-index", 1)["reason"])
        self.plan["packages"] = [pinned(package), pinned(retained)]
        self.assertEqual(self.call("binding-index"),
                         dict(schema_version=1, bindings=[], conflicts=[self.source_key]))

        (self.source / "skill.png").write_bytes(b"changed source")
        self.assertEqual(self.call("binding-index"), dict(schema_version=1, bindings=[], conflicts=[]))

    def test_incomplete_and_changed(self):
        self.call("prepare", 2)
        self.call("package", 2)
        (self.source / "skill.png").write_bytes(b"changed")
        self.call("run", 1)
        (self.source / "skill.png").unlink()
        self.assertEqual(len(self.call("discover")["skipped"]), 1)
        self.assertFalse(list(self.state.glob("*/handoff.zip")))

    def test_fail_closed(self):
        self.review()
        for obj, key, bad in [(self.row, "position", 0), (self.row, "outfit_name_ko", "wrong"),
                              (self.row, "record_sha256", "wrong"), (self.plan, "lookup_sha256", "wrong"),
                              (self.plan["provenance"], "approval", ""), (self.plan["provenance"], "batch", "old")]:
            with self.subTest(key=key), patch.dict(obj, {key: bad}):
                self.call("package", 1)
        self.assertFalse(list(self.state.glob("*/handoff.zip")))

    def test_owned_layout_discovery_and_legacy_export(self):
        path = self.source / "record.json"
        record = cli.read(path)
        for layout in ("FriendStandard", "FriendInheritance", None, "unsupported"):
            with self.subTest(layout=layout):
                record["metadata"]["record_type"] = layout
                path.write_bytes(cli.encode(record))
                result = self.call("discover")
                self.assertFalse(result["captures"])
                self.assertTrue(result["skipped"][0]["reason"])
        del record["metadata"]["record_type"]
        path.write_bytes(cli.encode(record))
        self.source_key, = self.call("discover")["captures"]
        self.plan["sources"] = [self.source_key]
        self.review()
        with zipfile.ZipFile(self.call("package")["archive"]) as z:
            with zipfile.ZipFile(io.BytesIO(z.read("records.zip"))) as inner:
                self.assertNotIn("record_type", json.loads(inner.read("capture-01/record-kr.json"))["metadata"])

    def test_six_placeholders_and_mixed_history(self):
        def sample(i, layout="InheritanceOnly"):
            record = cli.read(self.source / "record.json")
            record["metadata"]["record_type"] = layout
            record["metadata"]["record_id"]["self"] = str(i)
            record["evaluation_value"] = 0
            record["status"] = dict.fromkeys(record["status"], 0)
            record["factors"]["self"] = [dict(id=0, star=2), dict(id=i, star=1)]
            return cli.encode(record)

        six = {str(i): sample(i) for i in range(1, 7)}
        self.assertEqual(cli.compare(six, [], {}), {})
        supplied = {cli.sha256(raw): [1] * 6 for raw in six.values()}
        self.assertEqual(cli.compare(six, [], supplied), {})
        standard = sample(7, "Standard")
        for current, prior in ((standard, six["1"]), (six["1"], standard)):
            self.assertEqual(cli.compare({"incoming": current}, [prior], {}), {})
            self.assertEqual(cli.compare({"incoming": current}, [prior], {
                cli.sha256(current): [1] * 6, cli.sha256(prior): [1] * 6}), {})
        legacy = json.loads(sample(8))
        del legacy["metadata"]["record_type"]
        peer = cli.encode(legacy)
        match = cli.compare({"new": standard}, [peer], {})["new"]
        self.assertEqual(match["matches"], {cli.sha256(peer): ["score_and_stats"]})
        for previous in (six["1"], sample(1, "Standard")):
            with self.assertRaisesRegex(ValueError, "Previously exported"):
                cli.compare({"new": six["1"]}, [previous], {})
        other = json.loads(six["1"])
        other["metadata"]["record_id"]["self"] = "distinct"
        match = cli.compare({"new": cli.encode(other)}, [six["1"]], {})["new"]
        self.assertEqual(match["matches"], {cli.sha256(six["1"]): ["ordered_factors"]})
        self.assertIsNone(match["numbers"])
        other["factors"]["self"].reverse()
        self.assertEqual(cli.compare({"new": cli.encode(other)}, [six["1"]], {}), {})

    def test_inheritance_package_history_drops_old_attestation(self):
        record = cli.read(self.source / "record.json")
        record["metadata"]["record_type"] = "InheritanceOnly"
        raw = cli.encode(record)
        digest = cli.sha256(raw)
        batch = self.state / cli.sha256(b"previous")
        batch.mkdir()
        records = archive({"capture-01/record-kr.json": raw})
        receipt = dict(batch=batch.name, records_sha256=cli.sha256(records),
                       entries=[dict(capture_key="sha256:" + digest, source_sha256="previous")],
                       comparison=dict(verified_numbers={digest: [0] * 6}))
        package = archive({"owner-identity-receipt.json": cli.encode(receipt), "records.zip": records})
        path = batch / "handoff.zip"
        path.write_bytes(package)
        path.with_suffix(".sha256").write_text(cli.sha256(package), encoding="ascii")
        self.assertEqual(cli.existing(self.state)["previous"], (batch.name, raw, None))
        self.assertEqual(path.read_bytes(), package)

    def test_mixed_package_ignores_inheritance_numbers_and_rechecks_peers(self):
        self.review()
        standard, observation = self.source_key, self.row
        first = self.source
        self.source = self.active / "second"
        self.source.mkdir()
        for name in cli.FILES:
            (self.source / name).write_bytes((first / name).read_bytes())
        record = cli.read(self.source / "record.json")
        record["metadata"]["record_type"] = "InheritanceOnly"
        record["metadata"]["record_id"]["self"] = "second"
        (self.source / "record.json").write_bytes(cli.encode(record))
        originals = {p: p.read_bytes() for p in self.active.glob("*/*")}
        self.source_key, = set(self.call("discover")["captures"]) - {standard}
        self.plan = dict(state=str(self.state), config=self.plan["config"],
                         active=str(self.active), sources=[self.source_key],
                         delivery_mode="factor_identity_only", factor_identity_only_reason="fixture limited use")
        self.review()
        self.field_dependencies()
        self.plan["sources"].append(standard)
        self.plan["observations"][standard] = observation
        self.plan["provenance"]["batch"] = cli.sha256(cli.encode(sorted(self.plan["sources"])))
        digest = self.row["record_sha256"]
        standard_digest = observation["record_sha256"]
        self.plan["verified_numbers"] = {digest: [4] * 6, standard_digest: [4] * 6}
        self.plan["numeric_reports"] = {self.source_key: dict(path="not-applicable", sha256="ignored")}
        pending = self.call("verify", 2)["possible_repeats"]
        incoming, = pending
        match = pending[incoming]
        self.assertEqual(list(match["matches"].values()), [["ordered_factors"]])
        self.plan["repeat_review"] = {incoming: dict(basis="checked", comparison=match)}
        self.call("verify")
        prior = self.root / "prior.json"
        record["metadata"]["record_id"]["self"] = "third"
        record["metadata"]["region"] = "KR"
        # A prior export carries the reviewed factors, not the native prediction.
        record["factors"] = {k: [dict(id=0, star=2)] for k in record["factors"]}
        prior.write_bytes(cli.encode(record))
        self.plan["prior_exports"] = [str(prior)]
        refreshed = self.call("package", 2)
        self.assertEqual(refreshed["stage"], "repeat_review_pending")
        self.assertEqual(refreshed["possible_repeats"][incoming]["matches"][cli.app.kr.digest(prior)],
                         ["ordered_factors"])
        del self.plan["prior_exports"]
        with zipfile.ZipFile(self.call("package")["archive"]) as z:
            receipt = json.loads(z.read("owner-identity-receipt.json"))
            self.assertEqual(receipt["comparison"]["verified_numbers"], {standard_digest: [4] * 6})
            self.assertEqual([r["sid_zero"] for r in receipt["entries"]], [3, 3])
            with zipfile.ZipFile(io.BytesIO(z.read("records.zip"))) as inner:
                records = [json.loads(inner.read(name)) for name in inner.namelist()]
            self.assertCountEqual([r["metadata"]["record_type"] for r in records], ["InheritanceOnly", "Standard"])
            for exported in records:
                self.assertEqual(exported["factors"], {k: [dict(id=0, star=2)] for k in record["factors"]})
        self.assertEqual({p: p.read_bytes() for p in originals}, originals)
        archived = self.state / self.plan["provenance"]["batch"] / "handoff.zip"
        plan = dict(captures=[str(first), str(self.source)],
                    packages=[dict(path=str(archived), sha256=cli.sha256(archived.read_bytes()))])
        self.assertEqual(cli.binding_index(plan), dict(schema_version=1, conflicts=[], bindings=[
            dict(source_sha256=row["source_sha256"], capture_key=row["capture_key"],
                 package_batch=receipt["batch"]) for row in receipt["entries"]]))
        self.assertEqual({p: p.read_bytes() for p in originals}, originals)
        self.assertIsNone(cli.existing(self.state)[self.source_key][2])
        self.plan["archive"] = self.call("package")["archive"]
        result = self.receive(self.call("certify"))
        self.assertEqual(result["counts"], {"unverified": 1, "inapplicable": 1})
        self.plan["training_reviews"] = {"sha256:" + digest: {}}
        self.assertIn("InheritanceOnly", self.call("certify", 1)["reason"])
        key = "sha256:" + standard_digest
        value = cli.read(first / "record.json")["evaluation_value"]
        self.plan["training_reviews"] = {key: dict(source_sha256=standard, field="evaluation_value",
                                                 native=value, checked=value, basis="pixels", use="display")}
        self.plan["delivery_mode"] = "certified"
        self.assertEqual(self.call("run")["counts"], {"verified": 1, "inapplicable": 1})

    def test_history(self):
        self.review()
        result = self.call("run")
        with zipfile.ZipFile(result["archive"]) as z, zipfile.ZipFile(io.BytesIO(z.read("records.zip"))) as inner:
            raw = inner.read("capture-01/record-kr.json")
        with self.assertRaises(ValueError):
            cli.compare({"new": raw}, [raw], {})
        repeat = json.loads(raw)
        repeat["metadata"]["record_id"]["self"] = "other"
        self.assertIn("new", cli.compare({"new": cli.encode(repeat)}, [raw], {}))

    def test_session_and_installation(self):
        self.review()
        proof = self.plan["provenance"]
        del proof["approval"]
        digest = self.plan["card_list_sha256"]
        proof.update(mode="session", before=digest, after="wrong")
        self.call("verify", 1)
        proof["after"] = digest
        self.call("verify")
        proof.update(mode="installation", baseline_list=digest, baseline_model=digest,
                     continuous_fresh_process=True, recognizer_version="wrong")
        self.plan["character_model"] = self.plan["card_list"]
        self.call("verify", 1)
        proof["recognizer_version"] = self.adapter.fixture.record["metadata"]["recognizer_version"]
        self.call("verify")
        proof["continuous_fresh_process"] = False
        self.call("verify", 1)

    def test_runtime_is_additional_and_private(self):
        meta = self.adapter.fixture.record["metadata"]
        self.source = self.source.rename(self.active / meta["record_id"]["self"])
        self.review()
        proof = self.plan["provenance"]
        model = self.root / "model"
        model.write_bytes(b"approved model")
        self.plan["character_model"] = str(model)
        proof.update(mode="installation", baseline_list=self.plan["card_list_sha256"],
                     baseline_model=cli.sha256(model.read_bytes()), continuous_fresh_process=True)
        self.field_dependencies()
        legacy = self.call("verify")
        root = self.root / "kr_recognition"
        directory = root / self.source.name
        path = directory / "recognition-provenance.json"
        receipt = dict(schema_version=1, generation="11111111-1111-4111-8111-111111111111",
                       record_id=self.source.name, region=meta["region"], recognizer_version=meta["recognizer_version"],
                       ordered_mapping_sha256=proof["baseline_list"], character_onnx_sha256=proof["baseline_model"],
                       record_sha256=cli.app.kr.digest(self.source / "record.json"),
                       prediction_sha256=cli.app.kr.digest(self.source / "prediction.json"),
                       factor_png_sha256=cli.app.kr.digest(self.source / "factor.png"))
        pin = dict(generation=receipt["generation"])
        self.plan["runtime_receipts"] = dict(root=str(root), pins={self.source_key: pin})
        self.call("verify", 1)
        directory.mkdir(parents=True)

        def write(data):
            path.write_bytes(data)
            pin["sha256"] = cli.sha256(data)

        for key in receipt:
            with self.subTest(key=key):
                write(cli.encode({**receipt, key: True if key == "schema_version" else "other"}))
                self.call("verify", 1)
        write(b'{"schema_version":1,')
        self.call("verify", 1)
        write(cli.encode(receipt))
        proof["continuous_fresh_process"] = False
        self.call("verify", 1)
        proof["continuous_fresh_process"] = True
        result = self.call("package")
        self.assertEqual(result["runtime_receipts_verified"], 1)
        self.assertEqual(result["sha256"], legacy["sha256"])
        self.plan["archive"] = result["archive"]
        issued = self.call("certify")
        self.plan["require_runtime"] = True
        self.assertEqual(self.receive(issued)["stage"], "fields_checked")
        value = self.adapter.fixture.record["evaluation_value"]
        key = "sha256:" + self.row["record_sha256"]
        self.plan["training_reviews"] = {key: dict(source_sha256=self.source_key, field="evaluation_value",
                                                 native=value, checked=value, basis="pixels", use="display")}
        self.plan["delivery_mode"] = "certified"
        ready = self.call("finalize")
        self.assertEqual(ready["runtime_receipts_verified"], 1)
        saved = self.plan.pop("runtime_receipts")
        self.assertIn("runtime coverage", self.call("finalize", 1)["reason"])
        self.plan["runtime_receipts"] = saved
        path.write_bytes(path.read_bytes() + b" ")
        self.call("verify", 1)
        write(cli.encode(receipt))
        (directory / "regenerated").mkdir()
        self.call("verify", 1)
        self.assertEqual(cli.read(path), receipt)

    def test_initial_admission(self):
        record = self.adapter.fixture.record
        record.pop("future_extension")
        meta = record["metadata"]
        self.source = self.source.rename(self.active / meta["record_id"]["self"])
        current = self.source / "record.json"
        current.write_bytes(cli.encode(record))
        root = self.root / "kr_recognition"
        directory = root / self.source.name
        directory.mkdir(parents=True)
        receipt = directory / "recognition-provenance.json"
        original = directory / "native-record.json"
        admission = directory / "admission.json"
        model = self.root / "character.onnx"
        model.write_bytes(b"registered model")
        ordered = cli.encode([{"gid": 10}] * (record["trainee"]["card"] + 1))
        generation = "11111111-1111-4111-8111-111111111111"
        receipt.write_bytes(cli.encode(dict(schema_version=1, generation=generation, record_id=self.source.name,
            region=meta["region"], recognizer_version=meta["recognizer_version"],
            ordered_mapping_sha256=cli.sha256(ordered), character_onnx_sha256=cli.app.kr.digest(model),
            record_sha256=cli.app.kr.digest(current), prediction_sha256=cli.app.kr.digest(self.source / "prediction.json"),
            factor_png_sha256=cli.app.kr.digest(self.source / "factor.png"))))
        pin = dict(generation=generation, sha256=cli.app.kr.digest(receipt))

        def confirm():
            admission.write_bytes(cli.encode(dict(schema_version=1, receipt_sha256=pin["sha256"],
                                                   admitted_sha256=cli.app.kr.digest(current))))
            pin["admission_sha256"] = cli.app.kr.digest(admission)

        if os.environ.get("KR_ADMISSION_FLUTTER") == "1":
            # Optional cross-runtime test. Consume exactly what the desktop completion listener persisted.
            (directory / "record.json").write_bytes(current.read_bytes())
            subprocess.run([".fvm/flutter_sdk/bin/flutter", "test", "--no-pub", "--reporter", "expanded",
                            "--dart-define=UMACAPTURE_VARIANT=kr", f"--dart-define=KR_ADMISSION_FIXTURE={directory}",
                            "test/capture_merge_synchrony_test.dart", "--plain-name", "initial KR parent admission"],
                           check=True)
            (directory / "record.json").unlink()
            current.write_bytes((directory / "admitted.json").read_bytes())
            (directory / "admitted.json").unlink()
            pin["admission_sha256"] = cli.app.kr.digest(admission)
        else:
            original.write_bytes(current.read_bytes())
            linked = cli.read(current)
            linked["metadata"]["record_id"]["parent1"] = "stored"
            linked["metadata"]["relation_bonus"] = 0
            current.write_bytes(cli.encode(linked))
            confirm()

        self.source_key, = self.call("discover")["captures"]
        self.plan["sources"] = [self.source_key]
        self.review()
        self.plan["character_model"] = str(model)
        self.plan["provenance"].update(mode="installation", baseline_list=cli.sha256(ordered),
                                       baseline_model=cli.app.kr.digest(model), continuous_fresh_process=True)
        legacy = self.call("verify")
        self.plan["runtime_receipts"] = dict(root=str(root), pins={self.source_key: pin})
        result = self.call("package")
        self.assertEqual(result["sha256"], legacy["sha256"])
        self.assertEqual(result["runtime_receipts_verified"], 1)
        requests = {self.source_key: {"capture": str(self.source)}}
        admitted = current.read_bytes()
        for bad in (admitted + b" ", admitted.replace(b"stored", b"other"), original.read_bytes()):
            current.write_bytes(bad)
            with self.assertRaises(ValueError):
                cli.verify_runtime(self.plan, requests)
        current.write_bytes(admitted)
        saved = admission.read_bytes()
        admission.write_bytes(b"{")
        self.call("verify", 1)
        admission.write_bytes(saved)
        tampered = cli.read(current)
        tampered["evaluation_value"] += 1
        current.write_bytes(cli.encode(tampered))
        confirm()
        with self.assertRaisesRegex(ValueError, "non-inheritance"):
            cli.verify_runtime(self.plan, requests)
        current.write_bytes(admitted)
        admission.write_bytes(saved)
        pin["admission_sha256"] = cli.app.kr.digest(admission)
        (directory / "regenerated").mkdir()
        self.call("verify", 1)

    def test_pinned_numeric_and_tamper(self):
        self.review()
        report = self.root / "numeric.json"
        fields = ("evaluation_value", "speed", "stamina", "power", "guts", "intelligence")
        inputs = ("record.json", "prediction.json", "skill.png")
        report.write_bytes(cli.encode(dict(complete=True, fields={
            k: dict(status="resolved", value=i) for i, k in enumerate(fields)},
            inputs_sha256={k: cli.app.kr.digest(self.source / k) for k in inputs})))
        pin = dict(path=str(report), sha256="wrong")
        self.plan["numeric_reports"] = {self.source_key: pin}
        self.call("package", 1)
        pin["sha256"] = cli.app.kr.digest(report)
        path = Path(self.call("package")["archive"])
        with zipfile.ZipFile(path) as z:
            receipt = json.loads(z.read("owner-identity-receipt.json"))
            self.assertEqual(receipt["comparison"]["verified_numbers"][self.row["record_sha256"]], list(range(6)))
        path.write_bytes(b"changed")
        self.call("status", 1)
        self.call("run", 1)

    def field_dependencies(self):
        lookup = Path(self.plan["lookup"])
        with closing(sqlite3.connect(lookup)) as db:
            db.executescript("""
                ALTER TABLE master_snapshot ADD COLUMN source_sha256;
                CREATE TABLE factor(factor_id, factor_group_id, stars);
                INSERT INTO factor VALUES (101, 1, 1), (102, 1, 2), (202, 2, 2);
            """)
            db.execute("UPDATE master_snapshot SET source_sha256=?", ("a" * 64,))
            db.commit()
        self.plan["lookup_sha256"] = cli.app.kr.digest(lookup)
        self.pin("lookup_receipt", dict(kind="owned_lookup_preparation", schema_version=1,
                 source_master_id="sha256:" + "b" * 64, master_id="sha256:" + self.plan["lookup_sha256"],
                 master_schema_version=2, master_source_sha256="a" * 64))
        self.pin("mapping", dict(schema_version=1, mapping_namespace="fixture@1",
                                 entries=[dict(sid=0, representative_factor_id=101)]))

    def pin(self, name, obj):
        path = self.root / (name + ".json")
        path.write_bytes(cli.encode(obj))
        self.plan[name] = str(path)
        self.plan[name + "_sha256"] = cli.app.kr.digest(path)

    def field_case(self):
        self.review()
        self.field_dependencies()
        self.plan["archive"] = self.call("package")["archive"]
        key = "sha256:" + self.row["record_sha256"]
        value = self.adapter.fixture.record["evaluation_value"]
        row = dict(source_sha256=self.source_key, field="evaluation_value", native=value,
                   checked=value, basis="pixels", use="display")
        self.plan["training_reviews"] = {key: row}
        return key, row

    def receive(self, issued, code=0):
        self.plan.update(manifest=issued["manifest"], records_sha256=issued["records_sha256"])
        return self.call("check-fields", code, "--sha256", issued["manifest_sha256"])

    def test_normal_certified_finalization_and_delivery_gate(self):
        key, row = self.field_case()
        self.plan.pop("delivery_mode")
        self.plan.pop("factor_identity_only_reason")
        path = Path(self.plan["archive"])
        original = path.read_bytes()
        flags = ["--sha256", cli.sha256(original), "--evidence", "fixture", "--stage"]
        self.call("record", 1, *flags, "upload_pending")
        row["checked"] += 1
        report = self.root / "partial.json"
        report.write_bytes(cli.encode(dict(complete=False, inputs_sha256={
            k: cli.app.kr.digest(self.source / k) for k in ("record.json", "prediction.json", "skill.png")})))
        self.plan["numeric_reports"] = {self.source_key: dict(path=str(report), sha256=cli.app.kr.digest(report))}
        result = self.call("run")
        self.assertEqual(result["stage"], "handoff_ready")
        self.assertEqual(result["counts"], {"corrected": 1})
        self.assertEqual(result["receiver"]["display_corrections"], {key: row})
        self.assertEqual(self.call("finalize"), result)
        self.assertEqual(path.read_bytes(), original)
        receipt = Path(result["finalization"])
        raw = receipt.read_bytes()
        receipt.write_bytes(b"changed")
        self.call("record", 1, *flags, "upload_pending")
        receipt.write_bytes(raw)
        self.call("record", 2, *flags, "upload_pending")
        self.call("status", 2)
        with patch.dict(row, {"checked": row["checked"] + 1}):
            self.call("finalize")
            self.call("record", 1, *flags, "uploaded")
        with patch.dict(self.plan, {"delivery_mode": "factor_identity_only",
                                   "factor_identity_only_reason": "changed"}):
            self.call("record", 1, *flags, "uploaded")
        manifest = Path(result["manifest"])
        raw = manifest.read_bytes()
        manifest.write_bytes(b"changed")
        self.call("status", 1)
        manifest.write_bytes(raw)
        self.call("record", 0, *flags, "uploaded")
        self.call("record", 2, *flags, "delivery_pending")
        self.call("record", 0, *flags, "delivered")

    def test_upload_gate_does_not_reload_a_replaced_plan(self):
        self.field_case()
        self.plan["delivery_mode"] = "certified"
        target = Path(self.plan["archive"])
        digest = cli.app.kr.digest(target)
        other = Handoff()
        other.setUp()
        self.addCleanup(other.doCleanups)
        record = cli.read(other.source / "record.json")
        record["metadata"]["record_id"]["self"] = "other-batch"
        (other.source / "record.json").write_bytes(cli.encode(record))
        other.source_key, = other.call("discover")["captures"]
        other.plan["sources"] = [other.source_key]
        other.field_case()
        other.plan["delivery_mode"] = "certified"
        ready = other.call("finalize")
        self.assertNotEqual(ready["batch"], target.parent.name)
        original_gate = cli.delivery_gate

        def replace_plan(plan, directory, args, *snapshot):
            self.path.write_bytes(cli.encode(other.plan))
            return original_gate(plan, directory, args, *snapshot)

        with patch.object(cli, "delivery_gate", side_effect=replace_plan):
            self.call("record", 1, "--stage", "upload_pending", "--sha256", digest,
                      "--evidence", "fixture")
        self.assertFalse((target.parent / "upload_pending.json").exists())
        self.assertFalse((Path(ready["archive"]).parent / "upload_pending.json").exists())

    def test_adjacent_milestone_race_cannot_skip_certified_validation(self):
        key, row = self.field_case()
        self.plan["delivery_mode"] = "certified"
        ready = self.call("finalize")
        good_plan = self.root / "good-plan.json"
        good_plan.write_bytes(cli.encode(self.plan))
        target = Path(ready["archive"])
        flags = ["--sha256", ready["sha256"], "--evidence", "fixture", "--stage"]
        self.plan["training_reviews"] = {key: dict(row, checked=row["checked"] + 1)}
        original_gate = cli.delivery_gate

        def concurrent_intent(plan, directory, args, *snapshot):
            delivery = original_gate(plan, directory, args, *snapshot)
            if args.stage == "uploaded":
                winner = cli.execute(cli.argparse.Namespace(command="record", stage="upload_pending",
                    sha256=ready["sha256"], evidence="competing fixture", plan=good_plan))
                self.assertEqual(winner["stage"], "upload_pending")
            return delivery

        with patch.object(cli, "delivery_gate", side_effect=concurrent_intent):
            self.call("record", 1, *flags, "uploaded")
        self.assertFalse((target.parent / "uploaded.json").exists())
        self.assertEqual(cli.read(target.parent / "upload_pending.json")["delivery"]["manifest_sha256"],
                         ready["manifest_sha256"])
        self.call("status", 1)
        self.plan["training_reviews"] = {key: row}
        self.call("record", 0, *flags, "uploaded")

    def test_status_does_not_report_a_concurrently_added_unchecked_intent(self):
        key, row = self.field_case()
        self.plan["delivery_mode"] = "certified"
        ready = self.call("finalize")
        good_plan = self.root / "good-plan.json"
        good_plan.write_bytes(cli.encode(self.plan))
        self.plan["training_reviews"] = {key: dict(row, checked=row["checked"] + 1)}
        original_gate = cli.delivery_gate

        def concurrent_intent(plan, directory, args, *snapshot):
            delivery = original_gate(plan, directory, args, *snapshot)
            if args.command == "status":
                cli.execute(cli.argparse.Namespace(command="record", stage="upload_pending",
                    sha256=ready["sha256"], evidence="competing fixture", plan=good_plan))
            return delivery

        with patch.object(cli, "delivery_gate", side_effect=concurrent_intent):
            self.assertIn("Ledger changed", self.call("status", 1)["reason"])
        self.call("status", 1)
        self.plan["training_reviews"] = {key: row}
        self.assertEqual(self.call("status", 2)["stage"], "upload_pending")

    def test_missing_explicit_declaration_and_interrupted_finalization(self):
        key, row = self.field_case()
        self.plan["delivery_mode"] = "certified"
        self.plan["training_reviews"] = {}
        self.assertIn("declaration", self.call("run", 1)["reason"])
        self.plan["training_reviews"] = {key: dict(row, checked=None, use="unresolved", basis="conflict")}
        original = cli.verification.publish_manifest

        def interrupt(path, raw):
            if path.name.startswith("handoff-finalization-"):
                raise OSError("interrupted")
            original(path, raw)

        with patch.object(cli.verification, "publish_manifest", side_effect=interrupt):
            self.assertIn("interrupted", self.call("run", 1)["reason"])
        result = self.call("finalize")
        self.assertFalse(result["training_complete"])
        self.assertEqual(result["counts"], {"unresolved": 1})
        self.assertEqual(self.call("run"), result)

    def test_receiver_needs_only_approved_claims_and_batch(self):
        key, row = self.field_case()
        issued = self.call("certify")
        legacy = self.receive(issued)
        for name in ("mapping", "lookup_receipt", "lookup"):
            Path(self.plan[name]).unlink()
        self.call("certify", 1)
        with patch.object(cli.verification, "dependencies", side_effect=AssertionError), \
                patch.object(cli.verification, "factor_ids", side_effect=AssertionError), \
                patch.object(sqlite3, "connect", side_effect=AssertionError):
            self.assertEqual(self.receive(issued), legacy)
            self.plan = {"archive": self.plan["archive"]}
            self.assertEqual(self.receive(issued), legacy)
        self.assertEqual(legacy["training_evaluation_reviews"], {key: row["native"]})
        self.assertEqual(self.call("check-fields", 1)["stage"], "error")
        self.call("check-fields", 1, "--sha256", "0" * 64)
        self.plan["require_runtime"] = 0
        self.receive(issued, 1)

    def test_receiver_rejects_incompatible_claims_even_when_pinned(self):
        key, row = self.field_case()
        issued = self.call("certify")
        self.receive(issued)
        original = cli.read(Path(issued["manifest"]))
        self.plan = {name: self.plan[name] for name in ("manifest", "archive", "records_sha256")}
        cases = [
            dict(schema_version=True), dict(batch="0" * 64), dict(extra=True),
            dict(lookup_sha256="0" * 64), dict(mapping_sha256="bad"), dict(lookup_receipt_sha256=None),
            dict(runtime_receipts_verified=True), dict(runtime_receipts_verified=0),
            dict(runtime_receipts_verified=2), dict(runtime_receipts_verified=1),
            dict(selected_factor_ids={}), dict(selected_factor_ids={key: [102]}),
            dict(selected_factor_ids={key: [True, 102, 102]}),
            dict(selected_factor_ids={key: [-1, 102, 102]}),
            dict(fields={key: dict(original["fields"][key], stats_use="display")}),
            dict(fields={key: dict(original["fields"][key], evaluation_state="corrected")}),
            dict(reviews={"foreign": row}), dict(reviews={key: dict(row, native=row["native"] + 1)}),
            dict(reviews={key: dict(row, field="speed")}), dict(reviews={key: dict(row, basis="ocr")}),
            dict(reviews={key: dict(row, use="scoring")}), dict(reviews={key: dict(row, source_sha256="old")}),
        ]
        for change in cases:
            with self.subTest(change=change):
                self.pin("manifest", dict(original, **change))
                self.call("check-fields", 1, "--sha256", self.plan["manifest_sha256"])

    def test_receiver_binds_inner_archive_and_record_sources(self):
        key, _ = self.field_case()
        issued = self.call("certify")
        self.receive(issued)
        original = cli.read(Path(issued["manifest"]))
        package = Path(self.plan["archive"])
        with zipfile.ZipFile(package) as outer:
            files = {name: outer.read(name) for name in outer.namelist()}
        for change in (dict(capture_key="sha256:" + "a" * 64), dict(source_sha256="b" * 64),
                       dict(groups={"self": 1}), None):
            with self.subTest(change=change):
                altered = files.copy()
                receipt = json.loads(files["owner-identity-receipt.json"])
                if change is None:
                    altered["records.zip"] += b" "
                else:
                    receipt["entries"][0].update(change)
                    altered["owner-identity-receipt.json"] = cli.encode(receipt)
                package.write_bytes(archive(altered))
                self.pin("manifest", dict(original, package_sha256=cli.app.kr.digest(package)))
                self.call("check-fields", 1, "--sha256", self.plan["manifest_sha256"])

    def test_detached_training_scope(self):
        key, row = self.field_case()
        archive = Path(self.plan["archive"])
        original = archive.read_bytes()
        calls = self.adapter.inference.call_count
        issued = self.call("certify")
        self.assertEqual(self.call("certify"), issued)
        self.assertEqual(issued["ocr_diagnostic"], dict(pixel_checked=1, exact=0, missing=1,
                                                        at_least_90_percent=False))
        exact = self.receive(issued)
        self.assertEqual(exact["training_evaluation_reviews"], {key: row["native"]})
        self.assertEqual(exact["display_corrections"], {})
        row["checked"] += 1
        correction = self.call("certify")
        self.assertNotEqual(issued["manifest_sha256"], correction["manifest_sha256"])
        checked = self.receive(correction)
        self.assertEqual(checked["display_corrections"], {key: row})
        self.assertTrue(checked["training_complete"])
        self.assertEqual(checked["training_evaluation_reviews"], {})
        for state, change in (("comparison_only", dict(use="comparison", basis="ocr")),
                              ("unresolved", dict(use="unresolved", basis="conflict", checked=None)),
                              ("unverified", None)):
            self.plan["training_reviews"] = {key: dict(row, **change)} if change else {}
            result = self.receive(self.call("certify"))
            self.assertEqual(result["counts"], {state: 1})
            self.assertFalse(result["training_complete"])
            self.assertEqual(result["training_evaluation_reviews"], {})
            self.assertEqual(result["display_corrections"], {})
        self.assertEqual(archive.read_bytes(), original)
        self.assertEqual(self.adapter.inference.call_count, calls)

    def test_manifest_interruption_retry_and_concurrent_publication(self):
        self.field_case()
        with patch.object(os, "fsync", side_effect=OSError("interrupted")):
            self.assertIn("interrupted", self.call("certify", 1)["reason"])
        self.assertFalse(list(self.state.glob("*/handoff-manifest-*.json")))
        issued = self.call("certify")
        self.assertEqual(self.call("certify"), issued)
        self.assertTrue(self.receive(issued)["training_complete"])

        def race(staged, destination):
            destination.write_bytes(Path(staged).read_bytes())
            raise FileExistsError()

        operation = (Path, "rename") if os.name == "nt" else (os, "link")
        with patch.object(*operation, autospec=True, side_effect=race):
            cli.verification.publish_manifest(self.root / "winner", b"same")
        self.assertEqual((self.root / "winner").read_bytes(), b"same")
        with self.assertRaisesRegex(ValueError, "readback mismatch"):
            cli.verification.publish_manifest(self.root / "winner", b"different")
        self.assertEqual((self.root / "winner").read_bytes(), b"same")

    def test_field_binding_failures(self):
        key, row = self.field_case()
        issued = self.call("certify")
        for change in (dict(native=row["native"] + 1), dict(field="speed"), dict(source_sha256="recapture"),
                       dict(basis="ocr"), dict(checked=True), dict(use="scoring")):
            self.plan["training_reviews"] = {key: dict(row, **change)}
            self.call("certify", 1)
        self.plan["training_reviews"] = {"other": row}
        self.call("certify", 1)
        self.plan["training_reviews"] = {key: row}
        self.receive(issued)
        self.plan["require_runtime"] = True
        self.assertIn("runtime coverage", self.receive(issued, 1)["reason"])
        del self.plan["require_runtime"]
        for pin in ("mapping_sha256", "lookup_receipt_sha256", "lookup_sha256", "records_sha256"):
            saved, self.plan[pin] = self.plan[pin], "0" * 64
            self.call("check-fields", 1, "--sha256", issued["manifest_sha256"])
            self.plan[pin] = saved
        path = Path(issued["manifest"])
        original = path.read_bytes()
        path.write_bytes(b'{"reviews":{},' + original[1:])
        self.receive(issued, 1)
        self.assertIn("Duplicate", self.call("check-fields", 1, "--sha256", cli.app.kr.digest(path))["reason"])
        path.write_bytes(original)
        Path(self.plan["archive"]).write_bytes(b"altered")
        self.receive(issued, 1)

    def test_provisional_threshold_never_certifies_ocr(self):
        fields = {i: dict(source_sha256=i, evaluation_state="verified") for i in range(10)}
        reviews = {i: dict(checked=i) for i in fields}
        reports = dict(enumerate(range(9)))
        metric = cli.verification.pixel_metrics
        self.assertTrue(metric(fields, reviews, reports)["at_least_90_percent"])
        reports[1] = 0
        self.assertFalse(metric(fields, reviews, reports)["at_least_90_percent"])
        self.assertIsNone(metric({}, {}, {})["at_least_90_percent"])

    def test_field_mapping_failures(self):
        self.field_case()
        mapping = cli.read(self.plan["mapping"])
        for sid, fid in ((1, 101), (0, 202), (0, 999)):
            mapping["entries"] = [dict(sid=sid, representative_factor_id=fid)]
            self.pin("mapping", mapping)
            self.call("certify", 1)
        receipt = cli.read(self.plan["lookup_receipt"])
        receipt["master_id"] = "sha256:" + "c" * 64
        self.pin("lookup_receipt", receipt)
        self.assertIn("receipt", self.call("certify", 1)["reason"])

    def test_optional_thumbnail(self):
        (self.source / "trainee.jpg").unlink()
        source, = self.call("discover")["captures"]
        self.plan["sources"] = [source]
        self.assertEqual(self.call("prepare", 2)["stage"], "review_pending")

    def test_repeat_decision_requires_current_peers(self):
        self.review()
        for i in range(2):
            other = cli.read(self.source / "record.json")
            other["metadata"]["record_id"]["self"] = str(i)
            path = self.root / f"prior-{i}.json"
            path.write_bytes(cli.encode(other))
            self.plan.setdefault("prior_exports", []).append(str(path))
            pending = self.call("package", 2)
            match = pending["possible_repeats"][self.source_key]
            self.assertEqual(len(match["matches"]), i + 1)
            self.plan["repeat_review"] = {self.source_key: dict(comparison=match, basis="checked")}
            self.call("verify")
        self.plan["repeat_review"][self.source_key]["comparison"]["record_sha256"] = "stale"
        self.call("package", 2)

    def test_previous_receipt_supplies_numbers(self):
        self.review()
        record = cli.read(self.source / "record.json")
        stats = record["status"]
        record["evaluation_value"] += 10
        numbers = [record["evaluation_value"], *(stats[k] for k in
                   ("speed", "stamina", "power", "guts", "intelligence"))]
        first = self.row["record_sha256"]
        self.plan["verified_numbers"] = {first: numbers}
        self.call("package")
        record["metadata"]["record_id"]["self"] = "second"
        (self.source / "record.json").write_bytes(cli.encode(record))
        self.source_key, = self.call("discover")["captures"]
        self.plan = dict(state=str(self.state), config=self.plan["config"],
                         active=str(self.active), sources=[self.source_key],
                         delivery_mode="factor_identity_only", factor_identity_only_reason="fixture limited use")
        self.review()
        result = self.call("package", 2)
        match = result["possible_repeats"][self.source_key]
        self.assertIn("score_and_stats", match["matches"][first])
        self.plan["verified_numbers"] = {first: [0] * 6}
        self.call("package", 1)

    def test_interrupted_event(self):
        self.review()
        digest = self.call("package")["sha256"]
        flags = ["--sha256", digest, "--evidence", "private evidence", "--stage"]
        self.call("record", 2, *flags, "upload_pending")
        def interrupt(fd):
            cli.os.ftruncate(fd, 3)
            raise OSError("interrupted")

        with patch.object(cli.os, "fsync", side_effect=interrupt) as write:
            self.call("record", 1, *flags, "uploaded")
        write.assert_called_once()
        self.assertEqual(self.call("status", 2)["stage"], "upload_pending")
        self.assertEqual(self.call("record", 0, *flags, "uploaded")["stage"], "uploaded")

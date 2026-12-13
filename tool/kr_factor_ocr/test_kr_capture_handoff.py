"""Offline integration with the existing synthetic factor adapter fixture."""
from contextlib import closing, redirect_stdout
import io
import json
from pathlib import Path
import sqlite3
import unittest
from unittest.mock import patch
import zipfile

from tool.kr_capture_handoff import __main__ as cli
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
        self.plan = dict(active=str(self.active), state=str(self.state), config=str(config))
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
        db = self.root / "shared.db"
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
        self.assertEqual(self.call("run"), result)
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

    def test_history(self):
        self.review()
        result = self.call("run")
        with zipfile.ZipFile(result["archive"]) as z, zipfile.ZipFile(io.BytesIO(z.read("records.zip"))) as inner:
            raw = inner.read("capture-01/record-kr.json")
        with self.assertRaises(ValueError):
            cli.compare({"new": raw}, [raw], {})
        repeat = json.loads(raw)
        repeat["metadata"]["record_id"]["self"] = "other"
        self.assertEqual(cli.compare({"new": cli.encode(repeat)}, [raw], {}), ["new"])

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

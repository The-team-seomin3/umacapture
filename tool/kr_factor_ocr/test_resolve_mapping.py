"""Consumer-side tests for the standalone public mapping resolver."""
import hashlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from tool.kr_capture_handoff import resolve_mapping as resolver


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


class MappingTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.cache = Path(temp.name)
        self.ns = "umacapture/JPN/recognizer@2026-10-26T11:00:00+0900"
        self.raw = (resolver.CATALOG / "JPN/2026-10-26/factor-sid-map.json").read_bytes()
        self.pin = digest(self.raw)
        self.index = (resolver.CATALOG / "index.json").read_bytes()

    def test_published_bytes_and_bindings(self):
        result = resolver.resolve(self.ns, self.pin, self.cache)
        self.assertEqual(result["mapping_namespace"], self.ns)
        self.assertEqual(result["mapping_id"], "sha256:" + self.pin)
        self.assertEqual(result["mapping_sha256"], self.pin)
        self.assertEqual(Path(result["mapping"]).read_bytes(), self.raw)
        self.assertTrue(self.raw.endswith(b"\n"))
        self.assertNotIn(b"\r", self.raw)
        entries = json.loads(self.raw)["entries"]
        self.assertEqual(len(entries), 881)
        self.assertEqual(sum(r["sid"] == 0 for r in entries), 1)

    def test_remote_fixed_revision_and_offline_reuse(self):
        revision = "1" * 40
        with patch.object(resolver, "urlopen", side_effect=[io.BytesIO(self.index), io.BytesIO(self.raw)]) as fetch:
            result = resolver.resolve(self.ns, self.pin, self.cache, revision)
            self.assertEqual(fetch.call_count, 2)
            for call in fetch.call_args_list:
                self.assertTrue(call.args[0].startswith(f"{resolver.REMOTE}/{revision}/data/factor-mappings/"))
        with patch.object(resolver, "read_catalog", side_effect=AssertionError):
            self.assertEqual(resolver.resolve(self.ns, self.pin, self.cache, revision), result)
            with self.assertRaisesRegex(ValueError, "namespace"):
                resolver.resolve(self.ns + "changed", self.pin, self.cache)
            Path(result["mapping"]).write_bytes(b"bad")
            with self.assertRaisesRegex(ValueError, "digest"):
                resolver.resolve(self.ns, self.pin, self.cache)
            self.assertEqual(Path(result["mapping"]).read_bytes(), b"bad")

    def test_reject_reformatted_or_stale_same_version_file(self):
        for pin in (digest(self.raw.rstrip()), "0" * 64, "../invalid"):
            with self.assertRaises(ValueError):
                resolver.resolve(self.ns, pin, self.cache)
        self.assertEqual(list(self.cache.iterdir()), [])

    def test_unknown_version_or_moving_ref(self):
        with patch.object(resolver, "urlopen", side_effect=AssertionError):
            with self.assertRaisesRegex(ValueError, "commit"):
                resolver.resolve(self.ns, self.pin, self.cache, "master")
            with self.assertRaisesRegex(ValueError, "Missing"):
                resolver.resolve(self.ns + "new", self.pin, self.cache)

    def test_malformed_or_ambiguous_index(self):
        item = json.loads(self.index)["mappings"][0]
        for rows in ([item, item], [dict(item, path="../factor-sid-map.json")],
                     [dict(item, region="KR")], [dict(item, schema_version=True)]):
            raw = json.dumps({"schema_version": 1, "mappings": rows}).encode()
            with patch.object(resolver, "read_catalog", return_value=raw) as read:
                with self.assertRaises(ValueError):
                    resolver.resolve(self.ns, self.pin, self.cache)
                self.assertEqual(read.call_count, 1)

    def test_invalid_mapping_even_with_matching_hash(self):
        zero = {"sid": 0, "representative_factor_id": 1}
        for rows in ([], [zero, zero], [dict(zero, sid=False)], [dict(zero, sid=1)],
                     [zero, dict(zero, sid=1)], [dict(zero, private="invalid")]):
            raw = json.dumps({"schema_version": 1, "mapping_namespace": self.ns, "entries": rows}).encode()
            with self.assertRaises(ValueError):
                resolver.verify(raw, self.ns, digest(raw))
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            resolver.document(b'{"a":0,"a":1}')

    def test_concurrent_install_never_overwrites(self):
        def install_other(source, target):
            target.write_bytes(b"other")
            raise FileExistsError
        with patch.object(resolver.os, "link", side_effect=install_other):
            with self.assertRaisesRegex(ValueError, "digest"):
                resolver.resolve(self.ns, self.pin, self.cache)
        self.assertEqual([p.read_bytes() for p in self.cache.iterdir()], [b"other"])

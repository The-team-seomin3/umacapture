import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing

from green_factor_catalog import catalog, digest


class GreenFactorCatalogTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.master = Path(self.tmp.name) / "master.mdb"
        with closing(sqlite3.connect(self.master)) as db, db:
            db.executescript("""
                CREATE TABLE skill_data(id, icon_id);
                CREATE TABLE text_data("index", category, text);
                INSERT INTO skill_data VALUES
                  (1,10000),(2,19999),(3,20181),(4,20000),(5,9999),
                  (6,10001),(6,20000),(7,10001),(8,10001),(9,10001),
                  (10,NULL),(11,0),(12,'10001'),(-1,10001),(13,10001);
                INSERT INTO text_data VALUES
                  (1,47,'a'),(2,47,'b'),(3,47,'c'),(4,47,'d'),(5,47,'e'),
                  (6,47,'f'),(7,47,'g'),(7,47,'other'),
                  (8,47,'   '),(9,12,'not a skill name'),
                  (10,47,'j'),(11,47,'k'),(12,47,'l'),(-1,47,'m');
            """)
        self.pin = digest(self.master)

    def test_unique_known_green_gids_and_readonly(self):
        result = catalog(self.master, self.pin)
        self.assertEqual(result, {"version": 1, "master_sha256": self.pin,
                                  "known": [1, 2, 3, 4, 5], "green": [1, 2, 3]})
        self.assertEqual(digest(self.master), self.pin)
        self.assertEqual(list(self.master.parent.iterdir()), [self.master])

    def test_pin_and_standalone_requirements(self):
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            catalog(self.master, "0" * 64)
        wal = Path(str(self.master) + "-wal")
        wal.write_bytes(b"synthetic pending journal")
        with self.assertRaisesRegex(ValueError, "standalone"):
            catalog(self.master, self.pin)
        self.assertEqual(digest(self.master), self.pin)

    def test_actual_cli_json_stdout(self):
        path = Path(__file__).with_name("green_factor_catalog.py")
        process = subprocess.run([sys.executable, "-B", str(path), "--master", str(self.master),
                                  "--master-sha256", self.pin], capture_output=True, text=True, check=True)
        self.assertEqual(json.loads(process.stdout), catalog(self.master, self.pin))
        self.assertEqual(process.stderr, "")
        bad = subprocess.run([sys.executable, "-B", str(path), "--master", str(self.master),
                              "--master-sha256", "0" * 64], capture_output=True, text=True)
        self.assertEqual(bad.returncode, 1)
        self.assertEqual(bad.stdout, "")


if __name__ == "__main__":
    unittest.main()

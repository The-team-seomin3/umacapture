"""Offline ONNX provisioning checks with synthetic archives and headers."""
import hashlib
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import fetch_deps


class OnnxProvisioning(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.target = root / "windows" / "onnxruntime"
        self.archive = root / "release.zip"
        with ZipFile(self.archive, "w") as archive:
            for name in ("lib/onnxruntime.dll", "lib/onnxruntime.lib", "lib/onnxruntime.pdb",
                         "include/onnxruntime_c_api.h", "include/onnxruntime_cxx_api.h",
                         "include/onnxruntime_float16.h", "include/onnxruntime_cxx_inline.h",
                         "include/onnxruntime_ep_c_api.h",
                         "LICENSE", "ThirdPartyNotices.txt"):
                archive.writestr("release/" + name, name)
        self.files = {fetch_deps.ONNX_URL: self.archive.read_bytes()}
        headers = {}
        for name, (url, _) in fetch_deps.ONNX_HEADERS.items():
            self.files[url] = name.encode()
            headers[name] = (url, hashlib.sha256(self.files[url]).hexdigest())
        self.last_header = url
        settings = patch.multiple(fetch_deps, REPO_ROOT=root, WINDOWS_DIR=self.target.parent,
                                  ONNX_SHA256=hashlib.sha256(self.archive.read_bytes()).hexdigest(),
                                  ONNX_HEADERS=headers)
        settings.start()
        self.addCleanup(settings.stop)
        download = patch.object(fetch_deps, "download", side_effect=self.download)
        self.download_mock = download.start()
        self.addCleanup(download.stop)

    def download(self, url, destination):
        if url not in self.files:
            raise OSError("unavailable")
        destination.write_bytes(self.files[url])

    def test_failed_download_and_bad_pin_leave_no_partial_tree(self):
        for url in (fetch_deps.ONNX_URL, self.last_header):
            original = self.files.pop(url)
            with self.assertRaisesRegex(SystemExit, "unavailable"):
                fetch_deps.fetch_onnxruntime(False, False)
            self.assertFalse(self.target.exists())
            self.files[url] = b"bad"
            with self.assertRaisesRegex(SystemExit, "SHA-256 mismatch"):
                fetch_deps.fetch_onnxruntime(False, False)
            self.assertFalse(self.target.exists())
            self.files[url] = original
        fetch_deps.fetch_onnxruntime(False, False)
        self.assertTrue((self.target / "lib/onnxruntime.pdb").exists())

    def test_existing_tree_requires_complete_inputs_and_valid_headers(self):
        fetch_deps.fetch_onnxruntime(False, True)
        self.assertFalse((self.target / "lib/onnxruntime.pdb").exists())
        self.download_mock.reset_mock()
        fetch_deps.fetch_onnxruntime(False, True)
        self.download_mock.assert_not_called()
        header = self.target / "include" / next(iter(fetch_deps.ONNX_HEADERS))
        header.write_bytes(b"wrong")
        with self.assertRaisesRegex(SystemExit, "--force"):
            fetch_deps.fetch_onnxruntime(False, True)
        header.unlink()
        with self.assertRaisesRegex(SystemExit, "missing or empty"):
            fetch_deps.fetch_onnxruntime(False, True)
        fetch_deps.fetch_onnxruntime(True, True)
        fetch_deps.check_onnxruntime(self.target)

    def test_reuse_rejects_missing_or_empty_transitive_headers(self):
        fetch_deps.fetch_onnxruntime(False, False)
        self.download_mock.reset_mock()
        for name in ("onnxruntime_float16.h", "onnxruntime_cxx_inline.h", "onnxruntime_ep_c_api.h"):
            header = self.target / "include" / name
            original = header.read_bytes()
            with self.subTest(header=name):
                header.unlink()
                with self.assertRaisesRegex(SystemExit, "--force"):
                    fetch_deps.fetch_onnxruntime(False, False)
                header.write_bytes(b"")
                with self.assertRaisesRegex(SystemExit, "--force"):
                    fetch_deps.fetch_onnxruntime(False, False)
                header.write_bytes(original)
        fetch_deps.fetch_onnxruntime(False, False)
        self.download_mock.assert_not_called()

    def test_failed_force_preserves_previous_installation(self):
        fetch_deps.fetch_onnxruntime(False, False)
        del self.files[self.last_header]
        with self.assertRaisesRegex(SystemExit, "unavailable"):
            fetch_deps.fetch_onnxruntime(True, True)
        fetch_deps.check_onnxruntime(self.target)
        self.assertTrue((self.target / "lib/onnxruntime.pdb").exists())
        self.assertEqual(list(self.target.parent.iterdir()), [self.target])

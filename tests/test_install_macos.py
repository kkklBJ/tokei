import importlib.util
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location(
    "desktop_install", Path(__file__).resolve().parents[1] / "scripts/install_macos.py")
installer = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(installer)
RELEASE = ("1.1.0", "url", "0" * 64)


class DesktopInstallTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.app = self.root / installer.APP

    def test_untrusted_download_rejected(self):
        data = dict(tag_name="v1.1.0", download_url="https://example.com/file", sha256="0"*64)
        with patch.object(installer, "fetch", lambda _, p: p.write_text(json.dumps(data))):
            with self.assertRaises(installer.Blocked):
                installer.release(self.root)

    def test_bad_digest_never_mounted(self):
        with patch.object(installer, "fetch", lambda _, p: p.write_bytes(b"wrong")), \
                patch.object(installer, "run") as run:
            with self.assertRaises(installer.Blocked):
                installer.stage(self.root, self.app, *RELEASE)
            run.assert_not_called()

    def test_conflicting_app_blocks_launch(self):
        with patch.object(installer.os, "getuid", return_value=501, create=True), \
                patch.object(installer, "run", return_value="/Applications/Tokei.app/Contents/MacOS/Tokei\n"):
            with self.assertRaises(installer.Blocked):
                installer.running(self.app)

    def test_current_or_newer_not_overwritten(self):
        self.app.mkdir()
        for number in ("1.1.0", "1.10.0"):
            with patch.object(installer, "running", return_value=True), \
                    patch.object(installer, "release", return_value=RELEASE), \
                    patch.object(installer, "verify", return_value=number), \
                    patch.object(installer, "stage") as stage:
                self.assertEqual(installer.install(self.root, self.app), (number, "CURRENT"))
                stage.assert_not_called()

    def test_local_build_preserved(self):
        (self.app / "Contents/MacOS").mkdir(parents=True)
        exe = self.app / installer.EXECUTABLE
        exe.touch(mode=0o755)
        with (self.app / "Contents/Info.plist").open("wb") as f:
            installer.plistlib.dump(dict(CFBundleIdentifier=installer.BUNDLE,
                CFBundleExecutable="Tokei", CFBundleShortVersionString="1.1.0", TokeiLocalBuild=True), f)
        with self.assertRaises(installer.Blocked):
            installer.verify(self.app)

    def test_restore_old_app_on_failed_validation(self):
        self.app.mkdir()
        (self.app / "old").touch()
        with patch.object(installer, "running", return_value=False), \
                patch.object(installer, "release", return_value=RELEASE), \
                patch.object(installer, "stage", lambda _, dest, *args: dest.mkdir()), \
                patch.object(installer, "verify", side_effect=["1.0.1", "1.0.1", installer.Blocked()]):
            with self.assertRaises(installer.Blocked):
                installer.install(self.root, self.app)
        self.assertTrue((self.app / "old").is_file())

    def test_launch_waits_for_matching_process(self):
        with patch.object(installer, "running", side_effect=[False, False, True, True]), \
                patch.object(installer, "run") as run, patch.object(installer.time, "sleep"):
            installer.launch(self.app)
            run.assert_called_once_with("/usr/bin/open", self.app)

    def test_open_success_without_process_is_not_success(self):
        with patch.object(installer, "running", return_value=False), \
                patch.object(installer, "run"), patch.object(installer.time, "sleep"):
            with self.assertRaises(installer.Blocked):
                installer.launch(self.app)

    def test_user_applications_fallback(self):
        user = self.root / "user"
        with patch.object(installer, "DIRECTORIES", (self.root, user)), \
                patch.object(installer.os, "access", return_value=False):
            self.assertEqual(installer.destination(), user / installer.APP)
            self.assertTrue(user.is_dir())

    def test_duplicate_installations(self):
        user = self.root / "user"
        (user / installer.APP).mkdir(parents=True)
        self.app.mkdir()
        with patch.object(installer, "DIRECTORIES", (self.root, user)):
            with self.assertRaises(installer.Blocked):
                installer.destination()

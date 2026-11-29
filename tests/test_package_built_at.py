"""The release record carries the wall-clock UTC time of the packaging step."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parent.parent
PACKAGE = (ROOT / 'scripts/package.py').read_text()
VERIFY = (ROOT / 'scripts/verify-package.py').read_text()
BUILD = (ROOT / 'scripts/trial/build-local-nightly.sh').read_text()


class BuiltAtTest(unittest.TestCase):
    def test_setup_record_gets_built_at_from_the_clock_unless_given(self):
        self.assertIn("'built_at': args.built_at", PACKAGE)
        self.assertIn('datetime.now(timezone.utc)', PACKAGE)

    def test_repeat_packaging_proof_reuses_the_recorded_time(self):
        self.assertIn("'--built-at', built_at", VERIFY)

    def test_offline_build_dependencies_cover_every_target(self):
        fetch = re.search(r'^\s*cargo fetch (.*)$', BUILD, re.M)
        self.assertIsNotNone(fetch)
        self.assertNotIn('--target', fetch[1])


if __name__ == '__main__':
    unittest.main()

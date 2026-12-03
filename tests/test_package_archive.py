"""Nightly compression can change the stream, not the checked payload."""
import gzip
from pathlib import Path
import sys
import tarfile
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
from package import archive
sys.path.pop(0)


class PackageArchiveTest(unittest.TestCase):
    def test_level_six_preserves_tar_bytes_and_repeats_exactly(self):
        files = {'bilibi-web': (bytes(range(256)) * 1000, 0o755),
                 'release.json': (b'{}\n', 0o644)}
        with tempfile.TemporaryDirectory() as tmp:
            first, repeat, prior = (Path(tmp) / n for n in ('build', 'repeat', 'prior'))
            archive(first, files, 1796248800, compresslevel=6)
            archive(repeat, files, 1796248800, compresslevel=6)
            archive(prior, files, 1796248800)
            self.assertEqual(first.read_bytes(), repeat.read_bytes())
            self.assertEqual(gzip.decompress(first.read_bytes()), gzip.decompress(prior.read_bytes()))
            with tarfile.open(first, 'r:gz') as packaged:
                self.assertEqual(packaged.getnames(), sorted(files))
                for name, (data, mode) in files.items():
                    self.assertEqual(packaged.getmember(name).mode, mode)
                    self.assertEqual(packaged.extractfile(name).read(), data)

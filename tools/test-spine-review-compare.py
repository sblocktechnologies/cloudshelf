import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from PIL import Image

SCRIPT = Path(__file__).with_name('spine-review-compare.py')

class PixelGateTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        for name in ['before', 'after', 'output']: (self.root / name).mkdir()
        self.image = Image.new('RGB', (100, 100), 'white')
        self.image.save(self.root / 'before/test.png')
        self.image.save(self.root / 'after/test.png')

    def tearDown(self):
        self.temp.cleanup()

    def run_gate(self):
        return subprocess.run([sys.executable, str(SCRIPT), str(self.root / 'before'), str(self.root / 'after'),
            str(self.root / 'output'), '--system-bottom', '10', '--verify'], capture_output=True).returncode

    def test_identical_pixels_pass_without_accepting_any_baseline(self):
        self.assertEqual(0, self.run_gate())
        self.assertTrue((self.root / 'before/test.png').exists())

    def test_more_than_half_percent_fails(self):
        for x in range(50): self.image.putpixel((x, 20), (254, 255, 255))
        self.image.save(self.root / 'after/test.png')
        self.assertNotEqual(0, self.run_gate())

    def test_only_explicit_system_bar_is_masked(self):
        self.image.paste('black', (0, 90, 100, 100))
        self.image.save(self.root / 'after/test.png')
        self.assertEqual(0, self.run_gate())

    def test_missing_frame_fails(self):
        (self.root / 'after/test.png').unlink()
        self.assertNotEqual(0, self.run_gate())

    def test_different_viewport_fails(self):
        Image.new('RGB', (101, 100)).save(self.root / 'after/test.png')
        self.assertNotEqual(0, self.run_gate())

if __name__ == '__main__': unittest.main()

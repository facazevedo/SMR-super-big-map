import io
import struct
import tempfile
import unittest
from pathlib import Path

from retail_probe_report import PNG_END, PNG_HEADER, parse_snapshots, report


class RetailProbeReportTests(unittest.TestCase):
    def test_filters_other_versions_and_paths(self):
        lines = io.StringIO(
            "SBM_RETAIL_V1 ready 411442\n"
            "SBM_RETAIL_V1 snapshot 405907 map_change Test Surface 20 20 4 unavailable\n"
            "SBM_RETAIL_V1 snapshot 411442 map_change Test Surface 20 20 4 ../blocked.png\n"
            "[debug] SBM_RETAIL_V1 snapshot 411442 save_loaded Test Underground 80 40 400 blocked\n"
        )
        self.assertEqual(parse_snapshots(lines, 411442), [{
            "revision": 411442, "event": "save_loaded", "map": "Test", "layer": "Underground",
            "width": 80, "height": 40, "sectors": 400, "capture": "blocked",
        }])

    def test_checks_for_capture_on_disk(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            log = directory / "stdout.log"
            name = "SBMRetail-411442-Test-34-1.png"
            log.write_text(f"SBM_RETAIL_V1 snapshot 411442 map_change Test Surface 20 20 4 {name}\n")
            path = directory / name
            self.assertEqual(report(log, directory, 411442)[0]["capture"], "missing_or_invalid")
            header = PNG_HEADER + struct.pack(">II", 1280, 720)
            path.write_bytes(header)
            self.assertEqual(report(log, directory, 411442)[0]["capture"], "missing_or_invalid")
            path.write_bytes(header + PNG_END)
            result = report(log, directory, 411442)[0]
            self.assertEqual(result["screenshot_size"], (1280, 720))
            self.assertEqual(result["screenshot"], str(path.resolve()))


if __name__ == "__main__":
    unittest.main()

"""Render the production model detail row, including its real wrapping layout."""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class ModelDetailLayoutTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Native SwiftUI layout requires macOS")
    def test_performance_badges_stay_within_half_width_model_card(self):
        sources = ROOT / "Tokei/Sources/Tokei"
        panel = (sources / "PanelView.swift").read_text()
        start = panel.index("    @ViewBuilder\n    func modelDetailRow(")
        end = panel.index("    /// 一行额度。", start)
        fixture = (ROOT / "tests/swift/ModelDetailLayoutCheck.swift").read_text()
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            check = directory / "LayoutCheck.swift"
            check.write_text(fixture.replace("    // PRODUCTION_FUNCTIONS", panel[start:end]))
            design = directory / "Design.swift"
            design.write_text((sources / "Design.swift").read_text().split("struct EqualHeightGrid:", 1)[0])
            binary = directory / "layout-check"
            result = subprocess.run([
                "swiftc", "-parse-as-library", "-module-cache-path", str(directory / "modules"),
                str(sources / "Model.swift"), str(sources / "L10n.swift"),
                str(sources / "PanelTypography.swift"), str(design), str(check), "-o", str(binary),
            ], capture_output=True, text=True, cwd=ROOT)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=45, cwd=ROOT)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("model detail overflow checks passed (48 layouts)", result.stdout)

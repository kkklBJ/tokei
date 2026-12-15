import sys
import subprocess
import tempfile
import unittest
from pathlib import Path

if __package__:
    from .native_render import check_renderer
else:
    from native_render import check_renderer


ROOT = Path(__file__).resolve().parents[1]


class QuotaHistoryTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_minute_aggregation_activity_and_retention(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "quota-history-check"
            subprocess.run(
                [
                    "swiftc",
                    "-parse-as-library",
                    "-framework", "Combine",
                    str(ROOT / "Tokei/Sources/Tokei/QuotaHistoryStore.swift"),
                    str(ROOT / "Tokei/Sources/Tokei/QuotaHistoryProjection.swift"),
                    str(ROOT / "Tokei/Sources/Tokei/L10n.swift"),
                    str(ROOT / "tests/swift/QuotaHistoryStoreCheck.swift"),
                    "-o", str(binary),
                ],
                check=True,
                cwd=ROOT,
            )
            result = subprocess.run(
                [str(binary)],
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertIn("quota history store checks passed", result.stdout)


    @unittest.skipUnless(sys.platform == "darwin", "macOS chart regression")
    def test_range_switch_does_not_show_old_curve_during_animation(self):
        sources = ROOT / "Tokei/Sources/Tokei"
        view = (sources / "QuotaHistoryView.swift").read_text()
        # Compile the production chart in the same file as the check so its
        # private types can be exercised without widening the app's interface.
        span = view.split("private enum QuotaHistorySpan:", 1)[1].split(
            "private struct QuotaHistoryFrame", 1
        )[0]
        chart = view.split("private struct QuotaHistoryChart:", 1)[1]
        check = (ROOT / "tests/swift/QuotaHistoryChartCheck.swift").read_text()
        check += "\n" + (ROOT / "tests/swift/QuotaInputCheck.swift").read_text()
        design = (sources / "Design.swift").read_text().split("struct EqualHeightGrid:", 1)[0]
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            chart_check = directory / "ChartCheck.swift"
            chart_check.write_text(
                "import AppKit\nimport Charts\nimport SwiftUI\n"
                + "private enum QuotaHistorySpan:" + span
                + "private struct QuotaHistoryChart:" + chart + "\n" + check
            )
            design_source = directory / "Design.swift"
            design_source.write_text(design)
            binary = directory / "quota-chart-check"
            compiled = subprocess.run([
                "swiftc", "-parse-as-library", "-module-cache-path", str(directory / "modules"),
                str(sources / "QuotaHistoryStore.swift"),
                str(sources / "QuotaHistoryProjection.swift"), str(sources / "L10n.swift"),
                str(sources / "PanelTypography.swift"), str(design_source), str(chart_check),
                "-o", str(binary),
            ], capture_output=True, text=True, cwd=ROOT)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=15)
            check_renderer(result, "Quota chart and popover")
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("quota chart range switch checks passed", result.stdout)
            self.assertIn("popover input checks passed", result.stdout)


    def test_tool_preference_and_sample_count_use_selected_tool(self):
        source = (ROOT / "Tokei/Sources/Tokei/QuotaHistoryView.swift").read_text()
        self.assertIn('@AppStorage("quotaHistoryTool") private var tool', source)
        self.assertIn('Text("\\(projection.hoverSamples.count)")', source)


if __name__ == "__main__":
    unittest.main()

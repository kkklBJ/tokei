import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

@unittest.skipUnless(sys.platform == 'darwin', 'macOS Swift adapters')
class MigrationAdapterTests(unittest.TestCase):
    def compile_check(self, fixture, sources, message):
        with tempfile.TemporaryDirectory() as tmp:
            target = Path(tmp)/'check'
            compiled = subprocess.run(['swiftc', '-parse-as-library', '-module-cache-path', str(Path(tmp)/'module-cache'), *[str(ROOT/'Tokei/Sources/Tokei'/x) for x in sources],
                            str(ROOT/'tests/swift'/fixture), '-o', str(target)], capture_output=True, text=True)
            self.assertEqual(compiled.returncode, 0, compiled.stdout + compiled.stderr)
            result = subprocess.run([str(target)], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn(message, result.stdout)

    def test_local_six_hour_regressions(self):
        self.compile_check('LocalQuotaHistoryCheck.swift', ['QuotaHistoryStore.swift','QuotaHistoryProjection.swift','L10n.swift'],
                           'quota history store checks passed')

    def test_daily_contract_and_calendar_series(self):
        self.compile_check('TrendContractCheck.swift', ['QuotaHistoryStore.swift','QuotaHistoryProjection.swift','DailyTokenSeries.swift','L10n.swift'],
                           'trend contract checks passed')

    def test_output_repository_cache_lifecycle(self):
        self.compile_check('OutputRateRepositoryCheck.swift', ['CodexOutputRate.swift','CodexOutputRateRepository.swift','L10n.swift'],
                           'output repository checks passed')

    def test_quota_navigation_and_rolling_archive(self):
        self.compile_check('QuotaNavigationCheck.swift', ['QuotaHistoryStore.swift', 'QuotaHistoryProjection.swift', 'L10n.swift'],
                           'quota navigation checks passed')

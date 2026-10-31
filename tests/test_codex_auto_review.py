import copy
import json
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest import mock
import test_codex_dedup as codex_fixtures
from test_codex_limits import USAGE

class CodexAutoReviewTests(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        self.day = '2026-10-23'
        for name, value in (('_SCAN_CACHE_FILE', str(self.root / 'scan_cache.json')), ('_LEDGER_FILE', str(self.root / 'ledger.json')), ('CODEX_DIR', str(self.root)), ('CODEX_ARCHIVED_DIR', str(self.root / 'archived'))):
            patcher = mock.patch.object(USAGE, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        USAGE._LEDGER_CACHE.update(data=None, dirty=False)

    def event(self, model, inputs=100, cached=80, output=10):
        return [self.day + 'T00:00:00+00:00', self.day, inputs, cached, output, 4, inputs, cached, output, 4, 1.0, model, model]

    def test_unmetered_review_events_do_not_add_tokens_cost_or_hours(self):
        days = {}
        paid = self.event('gpt-6.1-sol')
        USAGE._codex_add_event(days, paid)
        before = copy.deepcopy(days)
        for model in ('codex-auto-review', 'openai/codex-auto-review'):
            USAGE._codex_add_event(days, self.event(model))
            self.assertEqual(USAGE._codex_estimated_cost(model, 100, 80, 10), 0)
        self.assertEqual(days, before)

    def test_warm_scan_repairs_old_model_totals_without_reparsing_logs(self):
        fixture = codex_fixtures.CodexScanDedupTests()
        path = self.root / 'rollout-main.jsonl'
        path.write_text('\n'.join([fixture.session_meta('main'), fixture.turn_context(self.day + 'T00:00:00Z', 'gpt-6.1-sol'), fixture.token_count(self.day + 'T00:00:01Z', (100, 80, 10, 4), (100, 80, 10, 4)), fixture.turn_context(self.day + 'T00:00:02Z', 'codex-auto-review'), fixture.token_count(self.day + 'T00:00:03Z', (300, 240, 30, 8), (200, 160, 20, 4), rate_limits={'limit_id': 'codex', 'plan_type': 'pro', 'primary': {'used_percent': 28, 'window_minutes': 10080, 'resets_at': 1800000000}})]) + '\n')
        cache = {'v': USAGE._SCAN_CACHE_VERSION}
        with mock.patch.object(USAGE, 'fetch_codex_live_limits', return_value=None):
            USAGE.scan_codex(fixture.bounds(), cache)
            entry = cache['codex'][str(path)]
            paid_cost = USAGE._codex_estimated_cost('gpt-6.1-sol', 100, 80, 10)
            legacy = {'in': 300, 'cached': 240, 'out': 30, 'reason': 8, 'cost': paid_cost + 1.0, 'hours': [0] * 24, 'models': {'gpt-6.1-sol': {'in': 20, 'cr': 80, 'out': 10, 'reason': 4, 'cost': paid_cost}, 'codex-auto-review': {'in': 40, 'cr': 160, 'out': 20, 'reason': 4, 'cost': 1.0}}}
            legacy['hours'][datetime.fromisoformat(self.day + 'T00:00:00+00:00').astimezone().hour] = 330
            entry['days'] = entry['deduped_days'] = {self.day: legacy}
            entry.pop('accounting_version', None)
            USAGE._LEDGER_CACHE.update(data={'v': 1, 'tools': {}}, dirty=False)
            with mock.patch.object(USAGE, '_iter_codex_usage_records', side_effect=AssertionError('warm scan must reuse compact events')):
                result = USAGE.scan_codex(fixture.bounds(), cache)
        total = result['ranges']['all']
        self.assertEqual((total['in'], total['cached'], total['out'], total['reason']), (100, 80, 10, 4))
        self.assertEqual(set(total['models']), {USAGE._known_id_or_raw('gpt-6.1-sol')})
        self.assertAlmostEqual(total['cost'], paid_cost)
        self.assertEqual(sum(entry['days'][self.day]['hours']), 110)
        self.assertEqual(result['limits']['primary']['used_percent'], 28)
        self.assertEqual(result['plan'], 'pro')

    def test_legacy_ledger_without_sources_preserves_paid_totals(self):
        legacy = {'in': 300, 'cached': 240, 'out': 30, 'reason': 8, 'cost': 1.5, 'hours': [330] + [0] * 23, 'models': {'gpt-6.1-sol': {'in': 20, 'cr': 80, 'out': 10, 'cw': 0, 'reason': 4, 'cost': 0.5}, 'codex-auto-review': {'in': 40, 'cr': 160, 'out': 20, 'cw': 0, 'reason': 4, 'cost': 1.0}}}
        USAGE._LEDGER_CACHE.update(data={'v': 1, 'tools': {'codex': {self.day: legacy}}}, dirty=False)
        result = USAGE.ledger_reconcile('codex', {}, {})[self.day]
        self.assertEqual((result['in'], result['cached'], result['out'], result['reason'], result['cost']), (100, 80, 10, 4, 0.5))
        self.assertEqual(set(result['models']), {'gpt-6.1-sol'})
        self.assertEqual(result['hours'], [0] * 24)

    def test_archived_ledger_sources_exclude_review_and_keep_paid_usage(self):
        paid = {'in': 100, 'cached': 80, 'out': 10, 'reason': 4, 'cost': 0.5, 'hours': [110] + [0] * 23, 'models': {'gpt-6.1-sol': {'in': 20, 'cr': 80, 'out': 10, 'reason': 4, 'cost': 0.5}}}
        free = {'in': 200, 'cached': 160, 'out': 20, 'reason': 4, 'cost': 1.0, 'hours': [0, 220] + [0] * 22, 'models': {'codex-auto-review': {'in': 40, 'cr': 160, 'out': 20, 'reason': 4, 'cost': 1.0}}}
        old = USAGE._ledger_values(paid, free)
        old['_sources'] = {'paid': paid, 'review': free}
        original = copy.deepcopy(old)
        USAGE._LEDGER_CACHE.update(data={'v': 1, 'tools': {'codex': {self.day: old}}}, dirty=False)
        result = USAGE.ledger_reconcile('codex', {}, {})[self.day]
        self.assertEqual((result['in'], result['cached'], result['out'], result['reason']), (100, 80, 10, 4))
        self.assertEqual(result['cost'], 0.5)
        self.assertEqual(result['hours'], paid['hours'])
        self.assertEqual(result['models'], paid['models'])
        self.assertEqual(old, original)
        USAGE.ledger_flush()
        USAGE._LEDGER_CACHE.update(data=None, dirty=False)
        self.assertEqual(USAGE._codex_accounted_days({})[self.day]['models'], paid['models'])
if __name__ == '__main__':
    unittest.main()

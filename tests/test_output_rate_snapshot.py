import copy
import hashlib
import json
import os
from pathlib import Path
from unittest import mock
import unittest
import test_codex_output_rate as fixtures
from test_codex_limits import USAGE as U

class OutputRateSnapshotTests(unittest.TestCase):
    def setUp(self):
        self.f = fixtures.CodexOutputRateTests()
        self.f.setUp()
        self.addCleanup(self.f.doCleanups)

    def test_read_only_cache_and_identity_never_trigger_collection(self):
        self.f.single(500)
        Path(U._SCAN_CACHE_FILE).write_text(json.dumps(self.f.cache))
        root = Path(self.f.tmp.name)
        before = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in root.rglob('*') if p.is_file()}
        with mock.patch.object(U, '_load_scan_cache', side_effect=AssertionError('mutating loader')), \
             mock.patch.object(U, 'compute', side_effect=AssertionError('collection')):
            result = U.build_codex_output_rate('analysis', self.f.now)
            self.assertTrue(result['ready'])
            self.assertEqual(len(result['samples']), 1)
        after = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in root.rglob('*') if p.is_file()}
        self.assertEqual(before, after)

    def test_identity_tracks_source_and_published_deduplication(self):
        path, _ = self.f.single(500)
        first = U._codex_output_rate_identity(self.f.cache)
        entry = self.f.cache['codex'][path]
        for key, value in [('drop_count',1),('event_count',2),('canonical',False),('parsed_size',1)]:
            changed = copy.deepcopy(self.f.cache); changed['codex'][path][key] = value
            self.assertNotEqual(first, U._codex_output_rate_identity(changed))
        with open(path, 'a') as f: f.write('\n')
        self.assertNotEqual(first, U._codex_output_rate_identity(self.f.cache))
        source_changed = U._codex_output_rate_identity(self.f.cache)
        U._codex_write_event_cache(path, [])
        self.assertNotEqual(source_changed, U._codex_output_rate_identity(self.f.cache))

    def test_compressed_request_timing_uses_the_shared_decoder(self):
        try:
            from compression import zstd
        except ImportError:
            self.skipTest('Python zstd encoder unavailable')
        path, _ = self.f.single(500)
        original = Path(path)
        compressed = original.with_suffix('.jsonl.zst')
        compressed.write_bytes(zstd.compress(original.read_bytes()))
        rows = list(U._iter_codex_cached_events(path))
        U._codex_write_event_cache(str(compressed), rows)
        entry = self.f.cache['codex'].pop(path)
        stat = compressed.stat()
        entry.update(sig=f'{stat.st_mtime_ns}:{stat.st_size}', parsed_size=None)
        self.f.cache['codex'][str(compressed)] = entry
        original.unlink()
        result = self.f.build()
        self.assertFalse(result['partial'])
        self.assertEqual(len(result['samples']), 1)
        self.assertEqual(result['samples'][0]['tokens'], 500)

    def test_budget_exhaustion_is_partial_without_inventing_timing(self):
        path, _ = self.f.single(500)
        budget = {'remaining': 40}
        _, _, partial = U._codex_request_timings(path, self.f.cache['codex'][path], self.f.now, budget)
        self.assertTrue(partial)
        self.assertEqual(budget['remaining'], 0)

    def test_missing_codex_shard_is_not_ready(self):
        result = U.build_codex_output_rate('1h', self.f.now, _cache={'v':U._SCAN_CACHE_VERSION})
        self.assertFalse(result['ready'])

    def test_changed_source_during_analysis_is_marked_partial(self):
        self.f.single(500)
        original = U._codex_request_timings
        def changed(path, *args):
            result = original(path, *args)
            with open(path, 'a') as f: f.write('\n')
            return result
        with mock.patch.object(U, '_codex_request_timings', side_effect=changed):
            self.assertTrue(self.f.build()['partial'])

    def test_dashboard_read_only_uses_history_without_collecting(self):
        self.f.single(500)
        Path(U._SCAN_CACHE_FILE).write_text(json.dumps(self.f.cache))
        before = Path(U._SCAN_CACHE_FILE).read_bytes()
        with mock.patch.object(U, '_load_scan_cache', side_effect=AssertionError('mutating loader')), \
             mock.patch.object(U, 'compute', side_effect=AssertionError('collection')):
            result = U.build_dashboard('all', read_only=True)
        self.assertIn('daily', result)
        self.assertEqual(Path(U._SCAN_CACHE_FILE).read_bytes(), before)

import copy
import hashlib
import json
import tempfile
import unittest
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE as U


class MigrationHistoryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.day = (date.today() - timedelta(days=60)).isoformat()
        self.sid = 'history-session'
        self.key = hashlib.sha256(self.sid.encode()).hexdigest()
        self.ledger = {'v': U._LEDGER_VERSION, 'tools': {}}
        U._LEDGER_CACHE.update(data=self.ledger, dirty=False, urgent=False)
        patcher = mock.patch.object(U, '_LEDGER_FILE', str(self.root/'ledger.json'))
        patcher.start(); self.addCleanup(patcher.stop)
        patcher = mock.patch.object(U, '_SCAN_CACHE_FILE', str(self.root/'scan.json'))
        patcher.start(); self.addCleanup(patcher.stop)

    def snapshot(self, amount, proof=None, review=0):
        value = {'in': amount, 'cached': 0, 'out': 0, 'reason': 0, 'cost': 0,
                 '_accounting_version': 9, '_ledger_version': 9,
                 'models': {'paid': {'in': amount-review, 'out': 0, 'cr': 0, 'cw': 0, 'reason': 0, 'cost': 0}}}
        if review:
            value['models']['codex-auto-review'] = {'in': review, 'out': 0, 'cr': 0, 'reason': 0, 'cost': 0}
        if proof:
            value['_request_chain'] = proof
        return value

    def stored(self, source):
        self.ledger['tools']['codex'] = {self.day: {**source, '_sources': {self.key: copy.deepcopy(source)}}}
        return self.ledger['tools']['codex'][self.day]

    def test_discovered_session_id_replaces_path_source_once_including_flush(self):
        self.day = (date.today() - timedelta(days=1)).isoformat()
        path = str(self.root/'rollout.jsonl')
        old_key = hashlib.sha256(path.encode()).hexdigest()
        old = self.snapshot(100)
        old['_accounting_version'] = old['_ledger_version'] = 8
        self.ledger['tools']['codex'] = {self.day: {**old, '_sources': {old_key: copy.deepcopy(old)}}}
        # The published disk has no receipt yet; bootstrap only changes memory.
        U._save_ledger(self.ledger)
        def rows(amounts):
            return [[self.day+f'T00:00:0{i}+00:00', self.day, n, 0, 0, 0,
                     n, 0, 0, 0, 0, 'paid', f'request-{i}'] for i, n in enumerate(amounts)]
        size = U._codex_write_event_cache(path, rows([100]))
        entries = {path: {'canonical': True, 'sig': 'old', 'accounting_version': 8,
                          'event_count': 1, 'event_cache_size': size}}
        cache = {}
        U._codex_attach_source_proofs(entries, cache, {path: {self.day: old}}, {}, seed=True)
        size = U._codex_write_event_cache(path, rows([100, 50]))
        entries[path].update(session_id=self.sid, sig='new', event_count=2, event_cache_size=size)
        current = {self.sid: {self.day: self.snapshot(150)}}
        U._codex_attach_source_proofs(entries, cache, current, {})
        result = U.ledger_reconcile('codex', {self.day: self.snapshot(150)}, current)[self.day]
        self.assertEqual(result['in'], 150)
        self.assertEqual(set(result['_sources']), {self.key})
        U.ledger_flush()
        disk = json.loads((self.root/'ledger.json').read_text())['tools']['codex'][self.day]
        self.assertEqual(disk['in'], 150)
        self.assertEqual(set(disk['_sources']), {self.key})
        self.assertEqual(U._ledger_merge_sources(disk, disk['_sources'], 'codex')['in'], 150)

    def test_unproven_or_concurrently_changed_path_source_blocks_new_identity(self):
        old_key = hashlib.sha256(b'/old/path').hexdigest()
        proof = {'count': 1, 'digest': 'ab'*32}
        for missing_proof, concurrent_change in ((True, False), (False, True)):
            with self.subTest(missing_proof=missing_proof):
                old = self.snapshot(100, None if missing_proof else proof)
                alias = copy.deepcopy(old)
                if concurrent_change:
                    old['in'] = 175
                kept = {**old, '_sources': {old_key: old}}
                current = self.snapshot(150, {**proof, 'count': 2, 'base': proof['digest']})
                current['_source_aliases'] = {old_key: alias}
                result = U._ledger_merge_sources(kept, {self.key: current}, 'codex')
                self.assertEqual(result['in'], old['in'])
                self.assertEqual(set(result['_sources']), {old_key})
                self.assertTrue(result['_coverage_incomplete'])

    def test_higher_version_partial_or_larger_unproven_source_keeps_history(self):
        old = self.snapshot(1000); old['_accounting_version'] = 8
        for amount in (400, 1200):
            with self.subTest(amount=amount):
                kept = self.stored(old)
                result = U._ledger_merge_sources(kept, {self.key: self.snapshot(amount)}, 'codex')
                self.assertEqual(result['in'], 1000)
                self.assertTrue(result['_coverage_incomplete'])
                self.assertEqual(U._ledger_merge_sources(result, {self.key: self.snapshot(amount)}, 'codex')['in'], 1000)

    def test_known_review_correction_can_lower_history_without_repricing(self):
        proof = {'count': 1, 'digest': 'ab'*32, 'base': None}
        kept = self.stored(self.snapshot(1000, proof, review=200))
        current = self.snapshot(800, proof)
        result = U._ledger_merge_sources(kept, {self.key: current}, 'codex')
        self.assertEqual(result['in'], 800)
        self.assertNotIn('codex-auto-review', result['models'])
        self.assertEqual(U._ledger_merge_sources(result, {self.key: current}, 'codex')['in'], 800)

    def test_review_cleanup_can_bootstrap_paid_receipt_from_old_cache(self):
        path = str(self.root/'rollout.jsonl')
        rows = [[self.day+'T00:00:00+00:00', self.day, n, 0, 0, 0,
                 n, 0, 0, 0, 0, model, rid]
                for n, model, rid in ((800, 'paid', 'paid-1'),
                                      (200, 'codex-auto-review', 'review-1'))]
        size = U._codex_write_event_cache(path, rows)
        entries = {path: {'session_id': self.sid, 'canonical': True, 'sig': 'old',
                          'accounting_version': 8, 'event_count': 2, 'event_cache_size': size}}
        old = self.snapshot(1000, review=200)
        self.stored(old)
        U._codex_attach_source_proofs(entries, {}, {self.sid: {self.day: old}}, {}, seed=True)
        kept = self.ledger['tools']['codex'][self.day]['_sources'][self.key]
        self.assertEqual(kept['_request_chain']['count'], 1)
        current = self.snapshot(800, kept['_request_chain'])
        self.assertEqual(U._ledger_merge_sources(self.ledger['tools']['codex'][self.day],
                                               {self.key: current}, 'codex')['in'], 800)

    def test_flush_does_not_replace_a_day_with_partial_higher_version(self):
        old = self.snapshot(1000); old['_ledger_version'] = 8
        disk = {'v': 1, 'tools': {'codex': {self.day: {**old, '_sources': {self.key: old}}}}}
        partial = self.snapshot(400)
        U._LEDGER_CACHE.update(data={'v': 1, 'tools': {'codex': {self.day: {
            **partial, '_sources': {self.key: partial}}}}}, dirty=True, urgent=True)
        with mock.patch.object(U, '_load_ledger_from_disk', return_value=copy.deepcopy(disk)):
            U.ledger_flush()
        stored = json.loads((self.root/'ledger.json').read_text())['tools']['codex'][self.day]
        self.assertEqual(stored['in'], 1000)

    def test_pruned_unknown_aggregate_is_not_split_and_added_again(self):
        kept = self.snapshot(1000)
        for _ in range(2):
            kept = U._ledger_merge_sources(kept, {self.key: self.snapshot(1200)}, 'codex')
            self.assertEqual(kept['in'], 1000)
            self.assertTrue(kept['_coverage_incomplete'])

    def test_append_receipt_survives_pruning_restart_and_cache_rebuild(self):
        path = str(self.root/'rollout.jsonl')
        def row(amount, index):
            ts = self.day + f'T00:00:0{index}+00:00'
            return [ts, self.day, amount, 0, 0, 0, amount, 0, 0, 0, 0, 'paid', f'response-{index}']
        def files(rows):
            size = U._codex_write_event_cache(path, rows)
            return {path: {'session_id': self.sid, 'canonical': True, 'sig': str(len(rows)),
                           'event_count': len(rows), 'event_cache_size': size, 'drop_count': 0}}
        cache = {}
        initial = files([row(1000, 1)])
        source = self.snapshot(1000)
        self.stored(source)
        U._codex_attach_source_proofs(initial, cache, {self.sid: {self.day: source}}, {}, seed=True)
        self.assertIn('_request_chain', self.ledger['tools']['codex'][self.day]['_sources'][self.key])
        updated = files([row(1000, 1), row(50, 2)])
        current = self.snapshot(1050)
        U._codex_attach_source_proofs(updated, cache, {self.sid: {self.day: current}}, {})
        result = U.ledger_reconcile('codex', {self.day: current}, {self.sid: {self.day: current}})
        self.assertEqual(result[self.day]['in'], 1050)
        U.ledger_flush()
        disk = json.loads((self.root/'ledger.json').read_text())
        U._prune_ledger_sources(disk, today=date.today()+timedelta(days=60))
        self.assertIn('_request_chain', disk['tools']['codex'][self.day]['_sources'][self.key])
        U._LEDGER_CACHE.update(data=disk, dirty=False, urgent=False)
        # No scan cache/proof memo survives; immutable request prefixes do.
        current = self.snapshot(1050)
        U._codex_attach_source_proofs(updated, {}, {self.sid: {self.day: current}}, {})
        result = U.ledger_reconcile('codex', {self.day: current}, {self.sid: {self.day: current}})
        self.assertEqual(result[self.day]['in'], 1050)
        partial = self.snapshot(50)
        tail = files([row(50, 2)])
        U._codex_attach_source_proofs(tail, {}, {self.sid: {self.day: partial}}, {})
        self.assertEqual(U.ledger_reconcile('codex', {self.day: partial}, {self.sid: {self.day: partial}})[self.day]['in'], 1050)

    def test_candidate_cache_cannot_bootstrap_unknown_history_from_equal_totals(self):
        path = str(self.root/'rollout.jsonl')
        row = [self.day+'T00:00:00+00:00', self.day, 1000, 0, 0, 0, 1000, 0, 0, 0, 0, 'paid', 'new-unknown-response']
        size = U._codex_write_event_cache(path, [row])
        entries = {path: {'session_id': self.sid, 'canonical': True, 'sig': '1',
                          'accounting_version': 9, 'event_count': 1, 'event_cache_size': size}}
        source = self.snapshot(1000)
        self.stored(source)
        for _ in range(2):
            U._codex_attach_source_proofs(entries, {}, {self.sid: {self.day: source}}, {}, seed=True)
            self.assertNotIn('_request_chain', self.ledger['tools']['codex'][self.day]['_sources'][self.key])

    def test_failed_atomic_write_keeps_counters_and_receipts_together(self):
        old = self.snapshot(1000, {'count': 1, 'digest': 'ab'*32, 'base': None})
        self.stored(old)
        U._save_ledger(self.ledger)
        path = self.root/'ledger.json'
        before = path.read_bytes()
        current = self.snapshot(1050, {'count': 2, 'digest': 'cd'*32, 'base': 'ab'*32})
        U.ledger_reconcile('codex', {self.day: current}, {self.sid: {self.day: current}})
        with mock.patch.object(U.os, 'replace', side_effect=OSError('simulated interruption')):
            U._save_ledger(self.ledger)
        self.assertEqual(path.read_bytes(), before)
        # Restart from the last published ledger; replay the same extension.
        U._LEDGER_CACHE.update(data=json.loads(before), dirty=False, urgent=False)
        U.ledger_reconcile('codex', {self.day: current}, {self.sid: {self.day: current}})
        U.ledger_flush()
        stored = json.loads(path.read_text())['tools']['codex'][self.day]
        self.assertEqual(stored['in'], 1050)
        self.assertEqual(stored['_sources'][self.key]['_request_chain']['digest'], 'cd'*32)
        self.assertEqual(U.ledger_reconcile('codex', {self.day: current},
                                          {self.sid: {self.day: current}})[self.day]['in'], 1050)

    def test_no_reading_compact_events_for_unchanged_session(self):
        path = str(self.root/'rollout.jsonl')
        row = [self.day+'T00:00:00+00:00', self.day, 1, 0, 0, 0, 1, 0, 0, 0, 0, 'paid', 'response']
        size = U._codex_write_event_cache(path, [row])
        entries = {path: {'session_id': self.sid, 'canonical': True, 'sig': '1',
                          'event_count': 1, 'event_cache_size': size}}
        cache = {}
        U._codex_source_proofs(entries, cache)
        with mock.patch.object(U, '_iter_codex_cached_events', side_effect=AssertionError('warm scan reread event cache')):
            U._codex_source_proofs(entries, cache)

    def test_equal_timestamp_insert_requires_all_previously_identified_requests(self):
        path = str(self.root/'rollout.jsonl')
        def proof(ids):
            rows = [[self.day+'T00:00:00+00:00', self.day,
                     10, 0, 0, 0, 10, 0, 0, 0, 0, 'paid', rid] for rid in ids]
            size = U._codex_write_event_cache(path, rows)
            entries = {path: {'session_id': self.sid, 'canonical': True,
                              'sig': str(ids), 'event_count': len(rows), 'event_cache_size': size}}
            return U._codex_source_proofs(entries, {})[self.sid][self.day]
        old = self.snapshot(20, proof(['b', 'd']))
        self.stored(old)
        extended = self.snapshot(30, proof(['a', 'b', 'd']))
        self.assertTrue(U._codex_source_extends(extended, old))
        substituted = self.snapshot(30, proof(['a', 'b', 'c']))
        self.assertFalse(U._codex_source_extends(substituted, old))

if __name__ == '__main__':
    unittest.main()

import copy
from datetime import date
from unittest import mock
import unittest
from test_codex_limits import USAGE as U

class SpeedBasisTests(unittest.TestCase):
    def test_known_generation_request_mixed_and_unknown_counts(self):
        for flags, known, wait in [([False],1,0),([True],1,1),([False,True],2,1),([None],None,0),([False,None],1,0)]:
            with self.subTest(flags=flags):
                perf = {}
                for flag in flags:
                    U._perf_add(perf, 'm', 500, 10, 1, includes_wait=flag)
                summary = U._perf_summary(perf)
                self.assertEqual(summary['kn'], known)
                self.assertEqual(summary['en'], wait)
                self.assertEqual(summary['n'], len(flags))
                self.assertEqual(summary['tps'], 50)

    def test_legacy_event_is_unknown_but_explicit_new_flags_are_preserved(self):
        for flag in [None,False,True]:
            event = ['2026-10-30T10:00:00+08:00','2026-10-30',100,0,500,0,100,0,500,0,0,'gpt-6.1-sol','response',10,1]
            if flag is not None: event.append(flag)
            days = {}; U._codex_add_event(days,event)
            stats = U._perf_summary(days['2026-10-30']['perf'])
            self.assertEqual(stats['kn'], None if flag is None else 1)
            self.assertEqual(stats['en'], int(flag is True))

    def test_known_counts_survive_source_ledger_merge_and_subtraction(self):
        left = {'perf': {'m':{'n':2,'o':1000,'g':20,'kn':2,'en':1}}}
        right = {'perf': {'m':{'n':1,'o':500,'g':10,'kn':1,'en':0}}}
        total = U._ledger_values(left,right)
        self.assertEqual(total['perf']['m']['kn'],3)
        self.assertEqual(U._ledger_values(total,right,subtract=True)['perf']['m']['kn'],2)


    def test_generation_totals_exclude_wait_and_survive_ledger_merge(self):
        perf = {}
        for out, seconds, ttft, wait in [(600, 10, 2, False), (100, 3, None, True),
                                         (300, 7, None, None), (300, 3, 4, False)]:
            U._perf_add(perf, 'm', out, seconds, ttft, includes_wait=wait, track_generation=True)
        summary = U._perf_summary(perf)
        self.assertEqual(summary['generation'], {'o': 900, 'g': 13.0, 'n': 2})
        self.assertEqual((summary['n'], summary['tn']), (4, 2))
        legacy = {'perf': {'m': {'o': 100, 'g': 5, 'n': 1}}}
        new = {'perf': perf}
        merged = U._ledger_values(legacy, new)
        self.assertEqual(U._perf_summary(merged['perf'])['generation'], summary['generation'])
        self.assertNotIn('generation', U._perf_summary(U._ledger_values(merged, new, subtract=True)['perf']))

    def test_backfill_uses_deduplicated_events_and_only_updates_generation(self):
        day = date.today().isoformat()
        def row(response, output, seconds, ttft, wait):
            return [day + 'T10:00:00+08:00', day, 100, 0, output, 0,
                    100, 0, output, 0, 0, 'gpt-6.1-sol', response, seconds, ttft, wait]
        first = row('first', 600, 10, 2, False)
        second = row('second', 100, 5, None, True)
        third = row('third', 300, 3, 1, False)
        records = {'a': [first, second], 'b': [first, third]}
        entries = {}
        for path, rows in [('a', [first, second]), ('b', [third])]:
            days = {}
            for value in rows:
                U._codex_add_event(days, value)
            for stats in days[day]['perf'].values():
                stats.pop('generation', None)
            entries[path] = {'deduped_days': days, 'last_event_ts': first[0],
                             'event_cache_size': 500, 'event_count': 2}
        before = copy.deepcopy(entries)
        with mock.patch.object(U, '_iter_codex_cached_events', side_effect=lambda path, **_: iter(records[path])):
            self.assertTrue(U._codex_backfill_generation(entries, {'s': ['a', 'b']}, date.today()))
            self.assertFalse(U._codex_backfill_generation(entries, {'s': ['a', 'b']}, date.today()))
        for path, expected in [('a', (600, 10.0)), ('b', (300, 3.0))]:
            entry = entries[path]
            self.assertTrue(entry.pop('generation_perf_ready'))
            gen = entry['deduped_days'][day]['perf']['gpt-6.1-sol'].pop('generation')
            self.assertEqual((gen['o'], gen['g'], gen['n']), (*expected, 1))
        self.assertEqual(entries, before)

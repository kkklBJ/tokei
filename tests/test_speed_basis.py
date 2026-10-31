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

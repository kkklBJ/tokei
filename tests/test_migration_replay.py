import hashlib
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path


SPEC = importlib.util.spec_from_file_location(
    'migration_replay', Path(__file__).resolve().parents[1] / 'scripts/replay_migration_stage1.py')
REPLAY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(REPLAY)


class ReplaySourceIdentityTests(unittest.TestCase):
    def test_relocated_path_keeps_logical_source_and_values(self):
        old, new = '/original/no-session-id.jsonl', '/isolated/no-session-id.jsonl'
        digest = lambda value: hashlib.sha256(value.encode()).hexdigest()
        usage = {'in': 123, 'cost': 0.5, '_request_chain': {'count': 8}}
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp)
            path = state / 'ledger.json'
            path.write_text(json.dumps({'tools': {'codex': {'2026-10-30': {
                'in': 246, '_sources': {digest(old): usage, digest('session-id'): usage}}}}}))
            self.assertEqual(REPLAY.remap_ledger_source_paths(state, {old: new}), 1)
            day = json.loads(path.read_text())['tools']['codex']['2026-10-30']
            self.assertEqual(day['in'], 246)
            self.assertEqual(day['_sources'], {digest(new): usage, digest('session-id'): usage})
            self.assertEqual(REPLAY.remap_ledger_source_paths(state, {old: new}), 0)

    def test_collision_rejects_without_writing(self):
        digest = lambda value: hashlib.sha256(value.encode()).hexdigest()
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp)
            path = state / 'ledger.json'
            before = json.dumps({'tools': {'codex': {'2026-10-30': {
                '_sources': {digest('/old'): {'in': 1}, digest('/new'): {'in': 2}}}}}})
            path.write_text(before)
            with self.assertRaisesRegex(RuntimeError, 'collision'):
                REPLAY.remap_ledger_source_paths(state, {'/old': '/new'})
            self.assertEqual(path.read_text(), before)


if __name__ == '__main__':
    unittest.main()

import copy
import hashlib
import io
import json
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE


ROOT = Path(__file__).resolve().parents[1]


class CodexOutputRateTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.cache_path = Path(self.tmp.name) / "scan_cache.json"
        patcher = mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(self.cache_path))
        patcher.start()
        self.addCleanup(patcher.stop)
        self.now = int(datetime(2026, 10, 23, 7, 12, 30, tzinfo=timezone.utc).timestamp())
        self.minute = self.now // 60 * 60
        self.cache = {"v": USAGE._SCAN_CACHE_VERSION, "codex": {}}

    def test_generation_points_use_only_confirmed_first_output_windows(self):
        event = lambda count, response: self.event(self.minute, count, response_id=response)
        self.add("a.jsonl", [
            event(600, "generation") + [10, 2, False],
            event(300, "wait") + [12, None, True],
            event(500, "old") + [7, None, False],
        ])
        payload = USAGE.build_codex_output_rate("1h", self.now, _cache=self.cache)
        self.assertEqual(sum(point["output"] for point in payload["points"]), 1400)
        self.assertEqual([(s["tokens"], s["milliseconds"], s["timing"])
                          for s in payload["generation_samples"]], [(600, 10000, "generation")])

    def event(self, ts, output, model="gpt-test", response_id=None, reasoning=0):
        stamp = datetime.fromtimestamp(ts, timezone.utc).isoformat()
        # Deliberately large input/cache/reasoning values catch accidental double counting.
        return [stamp, stamp[:10], 100000, 80000, output, reasoning,
                100000, 80000, output, reasoning, 0.0, model, response_id]

    def add(self, name, events, session=None, canonical=True, drop=0):
        path = str(Path(self.tmp.name) / name)
        records = []
        for index, row in enumerate(events):
            ts = datetime.fromisoformat(row[0]).timestamp()
            turn = f"turn-{index}"
            usage = dict(zip(("input_tokens", "cached_input_tokens", "output_tokens", "reasoning_output_tokens"), row[6:10]))
            records.extend([
                self.native(ts - 5, "event_msg", type="task_started", turn_id=turn),
                self.native(ts, "token_usage_record", turn_id=turn, usage=usage,
                            response_id=row[12] or f"response-{index}", thread_token_usage=usage),
                self.native(ts, "event_msg", type="task_complete", turn_id=turn,
                            duration_ms=5000, time_to_first_token_ms=1000),
            ])
        Path(path).write_text("".join(json.dumps(r) + "\n" for r in records))
        USAGE._codex_write_event_cache(path, events)
        self.cache["codex"][path] = {
            "session_id": session or name, "canonical": canonical,
            "drop_count": drop, **USAGE._codex_event_metadata(events),
        }
        return path

    def native(self, ts, root, **payload):
        return {"timestamp": datetime.fromtimestamp(ts, timezone.utc).isoformat(),
                "type": root, "payload": payload}

    def rollout(self, path, records):
        Path(path).write_text("".join(json.dumps(r) + "\n" for r in records))
        self.cache["codex"][path]["parsed_size"] = Path(path).stat().st_size

    def single(self, output, reasoning=0, duration=5000, first=1000, model="model-a"):
        path = self.add("single", [self.event(self.minute, output, model, reasoning=reasoning)])
        records = [
            self.native(self.minute - duration / 1000, "event_msg", type="task_started", turn_id="turn"),
            self.native(self.minute, "token_usage_record", turn_id="turn", response_id="response", usage={
                "input_tokens": 100000, "cached_input_tokens": 80000,
                "output_tokens": output, "reasoning_output_tokens": reasoning}),
            self.native(self.minute, "event_msg", type="task_complete", turn_id="turn",
                        duration_ms=duration, time_to_first_token_ms=first),
        ]
        self.rollout(path, records)
        return path, records

    def build(self, period="1h"):
        return USAGE.build_codex_output_rate(period, self.now, _cache=self.cache)

    def test_speed_reader_batches_raw_reads(self):
        content = json.dumps({'timestamp': '2026-10-23T00:00:00Z', 'type': 'response_item',
                              'payload': {'type': 'function_call_output', 'output': 'x' * 8192}}).encode() + b'\n'
        class Raw(io.RawIOBase):
            def __init__(self):
                self.inner = io.BytesIO(content)
                self.reads = 0
            def readable(self): return True
            def read(self, size=-1):
                self.reads += 1
                return self.inner.read(size)
            def readinto(self, buffer):
                self.reads += 1
                data = self.inner.read(len(buffer))
                buffer[:len(data)] = data
                return len(data)
        raw = Raw()
        with mock.patch.object(USAGE, '_open_codex_rollout', return_value=raw):
            rows = list(USAGE._iter_codex_speed_records('synthetic', len(content)))
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0][1:3], ('response_item', 'function_call_output'))
        self.assertLess(raw.reads, 16, 'Raw reads must scale with chunks, not bytes')

    def test_large_earlier_source_cannot_starve_another_model(self):
        large = self.add('a-large', [self.event(self.minute, 1000, 'openai/gpt-6.1-sol', 'sol')])
        content = Path(large).read_bytes()
        noise = json.dumps(self.native(self.minute - 10, 'response_item',
                                      type='function_call_output', output='x' * 16000)).encode() + b'\n'
        Path(large).write_bytes(noise + content)
        self.cache['codex'][large]['parsed_size'] = Path(large).stat().st_size
        self.add('z-small', [self.event(self.minute, 500, 'openai/gpt-6.1-terra', 'terra')])
        original = USAGE._codex_request_timings
        spent = []
        def timing(path, entry, now, budget):
            before = budget['remaining']
            result = original(path, entry, now, budget)
            spent.append(before - budget['remaining'])
            return result
        with mock.patch.object(USAGE, '_CODEX_SPEED_READ_BUDGET', 4096), \
             mock.patch.object(USAGE, '_codex_request_timings', side_effect=timing):
            result = self.build()
        self.assertEqual({x['model'] for x in result['samples']},
                         {'openai/gpt-6.1-sol', 'openai/gpt-6.1-terra'})
        self.assertEqual(sum(x['output'] for x in result['points']), 1500)
        self.assertLessEqual(sum(spent), 4096, 'All sources share one decoded-read budget')
        self.assertTrue(result['partial'])

    def test_compressed_timing_stream_keeps_decoded_budget_and_never_seeks(self):
        from test_codex_zstd_rollout import _zstd_compress
        original = self.add('compressed.jsonl.zst', [self.event(self.minute, 500)])
        content = Path(original).read_bytes()
        noise = json.dumps(self.native(self.minute - 10, 'response_item',
                                      type='function_call_output', output='x' * 16000)).encode() + b'\n'
        encoded = _zstd_compress(noise + content)
        if encoded is None:
            self.skipTest('no existing zstd encoder')
        Path(original).write_bytes(encoded)
        stat = Path(original).stat()
        self.cache['codex'][original]['sig'] = f'{stat.st_mtime_ns}:{stat.st_size}'
        self.assertEqual(len(self.build()['samples']), 1)
        # Physical compressed size is tiny; the limit must apply after decoding.
        with mock.patch.object(USAGE, '_CODEX_SPEED_READ_BUDGET', 2048):
            result = self.build()
        self.assertEqual(result['samples'], [])
        self.assertEqual(result['points'][0]['output'], 500)
        self.assertTrue(result['partial'])

    def test_tail_without_request_start_does_not_invent_speed(self):
        path, records = self.single(500)
        records.insert(1, self.native(self.minute - 1, 'response_item',
                                     type='function_call_output', output='x' * 16000))
        self.rollout(path, records)
        with mock.patch.object(USAGE, '_CODEX_SPEED_READ_BUDGET', 2048):
            result = self.build()
        self.assertEqual(result['samples'], [])
        self.assertEqual(result['points'][0]['output'], 500)
        self.assertTrue(result['partial'])

    def test_counts_only_output_by_completion_minute_and_model(self):
        self.add("a", [
            self.event(self.minute - 60 * 60, 999),
            self.event(self.minute - 58, 100, "model-a", reasoning=70),
            self.event(self.minute - 1, 50, "model-a", reasoning=30),
            self.event(self.minute - 1, 40, "model-b"),
            self.event(self.minute + 5, 25, "model-a"),
            self.event(self.now + 1, 999),
        ])
        result = self.build()
        self.assertTrue(result["ready"])
        self.assertFalse(result["partial"])
        self.assertEqual(result["points"], [
            {"timestamp": self.minute - 60, "model": "model-a", "output": 150},
            {"timestamp": self.minute - 60, "model": "model-b", "output": 40},
            {"timestamp": self.minute, "model": "model-a", "output": 25},
        ])

    def test_archive_fork_replay_and_shared_response_are_counted_once(self):
        first = self.event(self.minute - 60, 100, response_id="response-1")
        second = self.event(self.minute, 50, response_id="response-2")
        self.add("a-parent", [first], session="parent")
        self.add("b-copy", [first, second], session="parent", canonical=False)
        self.add("c-segment", [first, second], session="parent")
        self.add("d-child", [first, self.event(self.minute, 30, response_id="child-own")],
                 session="child", drop=1)
        self.assertEqual(sum(p["output"] for p in self.build()["points"]), 180)

    def test_deduplicates_before_filtering_overlapping_segments(self):
        self.add("a-old", [self.event(self.minute - 7200, 100, response_id="same")],
                 session="shared")
        self.add("b-new", [self.event(self.minute, 100, response_id="same"),
                           self.event(self.minute, 20, response_id="new")], session="shared")
        self.assertEqual(sum(p["output"] for p in self.build()["points"]), 20)

    def test_same_usage_in_independent_sessions_is_not_dropped(self):
        row = self.event(self.minute, 40)
        self.add("a", [row])
        self.add("b", [row])
        self.assertEqual(self.build()["points"][0]["output"], 80)

    def test_committed_event_count_excludes_unpublished_cache_tail(self):
        path = self.add("a", [self.event(self.minute, 10)])
        with open(USAGE._codex_event_cache_path(path), "a") as handle:
            handle.write(json.dumps(self.event(self.minute, 900)) + "\n")
        self.assertEqual(self.build()["points"][0]["output"], 10)

    def test_ranges_include_exact_start_and_current_minute_without_extrapolation(self):
        start = self.minute - 59 * 60
        self.add("a", [self.event(start - 1, 999), self.event(start, 100),
                       self.event(self.now, 20)])
        result = self.build()
        self.assertEqual(result["start"], start)
        self.assertEqual(result["end"], self.now)
        self.assertEqual(sum(p["output"] for p in result["points"]), 120)
        self.assertEqual(self.build("6h")["start"], self.minute - 359 * 60)
        local_midnight = datetime.fromtimestamp(self.now).astimezone().replace(
            hour=0, minute=0, second=0, microsecond=0)
        self.assertEqual(self.build("today")["start"], int(local_midnight.timestamp()))

    def test_missing_corrupt_or_short_sidecar_is_partial_without_rebuilding(self):
        path = self.add("a", [self.event(self.minute, 10)])
        sidecar = Path(USAGE._codex_event_cache_path(path))
        for contents in (None, "invalid JSON\n", ""):
            with self.subTest(contents=contents):
                if contents is None:
                    sidecar.unlink()
                else:
                    sidecar.write_text(contents)
                result = self.build()
                self.assertTrue(result["partial"])
                self.assertEqual(result["points"], [])

    def test_missing_or_incompatible_scan_cache_waits_for_main_refresh(self):
        for cache in ({}, {"v": -1}):
            result = USAGE.build_codex_output_rate(now_epoch=self.now, _cache=cache)
            self.assertFalse(result["ready"])
            self.assertEqual(result["points"], [])

    def test_does_not_scan_query_quota_write_or_change_existing_statistics(self):
        self.add("a", [self.event(self.minute, 100, reasoning=75)])
        self.cache_path.write_text(json.dumps(self.cache))
        cache_before = copy.deepcopy(self.cache)
        files_before = {p: p.read_bytes() for p in Path(self.tmp.name).rglob("*") if p.is_file()}
        with mock.patch.object(USAGE, "_load_scan_cache", side_effect=AssertionError("cache migration")), \
             mock.patch.object(USAGE, "compute", side_effect=AssertionError("collector run")), \
             mock.patch.object(USAGE, "fetch_codex_live_limits", side_effect=AssertionError("quota query")), \
             mock.patch.object(USAGE, "_save_scan_cache", side_effect=AssertionError("cache write")), \
             mock.patch.object(USAGE, "ledger_reconcile", side_effect=AssertionError("ledger update")):
            result = USAGE.build_codex_output_rate(now_epoch=self.now)
        self.assertEqual(result["points"][0]["output"], 100)
        self.assertEqual(self.cache, cache_before)
        self.assertEqual(files_before, {
            p: p.read_bytes() for p in Path(self.tmp.name).rglob("*") if p.is_file()
        })

    def test_cli_route_is_read_only_and_returns_the_view_payload(self):
        self.add("a", [self.event(self.minute, 100)])
        self.cache_path.write_text(json.dumps(self.cache))
        with mock.patch.object(USAGE.sys, "argv", ["usage.30s.py", "--codex-output-rate", "--period", "6h"]), \
             mock.patch.object(USAGE._time, "time", return_value=self.now), \
             mock.patch("builtins.print") as output:
            USAGE.codex_output_rate()
        payload = json.loads(output.call_args.args[0])
        self.assertEqual(payload["start"], self.minute - 359 * 60)
        self.assertEqual(payload["points"][0]["output"], 100)

    def test_native_one_call_includes_first_token_wait(self):
        self.single(500)
        sample, = self.build()["samples"]
        self.assertEqual((sample["timing"], sample["tokens"], sample["milliseconds"]), ("turn", 500, 5000))

    def test_reasoning_is_included_in_whole_request_output(self):
        self.single(1200, reasoning=200, duration=12000, first=2000)
        sample, = self.build()["samples"]
        self.assertEqual((sample["timing"], sample["tokens"], sample["milliseconds"]), ("turn", 1200, 12000))

    def test_short_answers_and_subsecond_requests_are_not_padded(self):
        for output, ms in ((99, 2000), (1000, 999), (1000, 0)):
            with self.subTest(output=output, ms=ms):
                self.single(output, duration=ms)
                self.assertEqual(self.build()["samples"], [])

    def test_short_decode_windows_do_not_discard_valid_request_timing(self):
        for output, reasoning, ms, first in ((380, 0, 7000, 6800),
                                              (400, 0, 2000, 1001), (496, 224, 11055, 10228)):
            with self.subTest(output=output):
                self.single(output, reasoning, ms, first)
                sample, = self.build()["samples"]
                self.assertEqual((sample["tokens"], sample["milliseconds"]), (output, ms))

    def test_short_decode_burst_still_uses_whole_request_time(self):
        self.single(1200, duration=10000, first=9500)
        sample, = self.build()["samples"]
        self.assertEqual((sample["timing"], sample["tokens"], sample["milliseconds"]), ("turn", 1200, 10000))

    def test_invalid_timing_and_reasoning_counts_are_not_samples(self):
        for output, reasoning, duration in ((1200, 0, 900), (1200, -1, 2000),
                                             (1200, 1201, 2000), (20000000, 0, 2000),
                                             (1200, 0, 7200000)):
            with self.subTest(case=(output, reasoning, duration)):
                self.single(output, reasoning, duration)
                self.assertEqual(self.build()["samples"], [])

    def test_first_token_metadata_does_not_change_request_metric(self):
        for first in (0, -1, 1000, 2001, 100000):
            self.single(1200, reasoning=200, duration=2000, first=first)
            sample, = self.build()["samples"]
            self.assertEqual((sample["tokens"], sample["milliseconds"]), (1200, 2000))

    def test_uniform_output_and_time_thresholds_include_reasoning(self):
        for output, reasoning, ms in ((100, 0, 1000), (100, 100, 2000), (1000, 1000, 9000)):
            self.single(output, reasoning, ms)
            sample, = self.build()["samples"]
            self.assertEqual((sample["timing"], sample["tokens"], sample["milliseconds"]), ("turn", output, ms))

    def test_mirrored_usage_in_either_order_is_one_call(self):
        for legacy_first in (False, True):
            path, records = self.single(500)
            record = records[1]
            usage = record["payload"]["usage"]
            record["payload"]["thread_token_usage"] = usage
            legacy = self.native(self.minute, "event_msg", type="token_count", info={
                "last_token_usage": usage, "total_token_usage": usage})
            middle = [legacy, record] if legacy_first else [record, legacy]
            self.rollout(path, [records[0], *middle, records[2]])
            sample, = self.build()["samples"]
            self.assertEqual((sample["timing"], sample["milliseconds"]), ("turn", 5000))

    def test_multi_call_turn_uses_request_windows_and_excludes_own_tool_wait(self):
        path = self.add("multi", [self.event(self.minute - 10, 1500), self.event(self.minute, 1200)])
        usage = lambda out: {"input_tokens": 100000, "cached_input_tokens": 80000,
                             "output_tokens": out, "reasoning_output_tokens": 0}
        self.rollout(path, [
            self.native(self.minute - 35, "event_msg", type="task_started", turn_id="multi"),
            self.native(self.minute - 25, "response_item", type="reasoning"),
            self.native(self.minute - 20, "response_item", type="function_call"),
            # Tool output is written before the old runtime publishes the call's usage.
            self.native(self.minute - 11, "response_item", type="function_call_output"),
            self.native(self.minute - 10, "token_usage_record", turn_id="multi", response_id="a", usage=usage(1500)),
            self.native(self.minute - 5, "response_item", type="message", role="assistant"),
            self.native(self.minute, "token_usage_record", turn_id="multi", response_id="b", usage=usage(1200)),
            self.native(self.minute, "event_msg", type="task_complete", turn_id="multi",
                        duration_ms=35000, time_to_first_token_ms=1000),
        ])
        samples = self.build()["samples"]
        self.assertEqual([(s["timing"], s["milliseconds"]) for s in samples], [("inferred", 15000), ("inferred", 11000)])

    def test_missing_start_prevents_turn_timing_being_assigned_to_a_segment(self):
        path, records = self.single(500)
        self.rollout(path, records[1:])
        self.assertEqual(self.build()["samples"], [])

    def test_committed_boundary_ignores_future_uncollected_calls(self):
        path, records = self.single(500)
        with open(path, "a") as handle:
            handle.write(json.dumps(self.native(self.minute + 1, "token_usage_record", turn_id="turn",
                response_id="uncollected", usage={"output_tokens": 9999})) + "\n")
        self.assertEqual(self.build()["samples"][0]["timing"], "turn")

    def test_missing_or_replaced_source_keeps_tokens_but_no_speed(self):
        path, records = self.single(500)
        Path(path).unlink()
        result = self.build()
        self.assertEqual(result["points"][0]["output"], 500)
        self.assertTrue(result["partial"])
        self.assertEqual(result["samples"], [])

    def test_cached_response_usage_must_match_native_timing_identity(self):
        path, records = self.single(500)
        response = hashlib.sha256(b"response").hexdigest()
        rows = [self.event(self.minute, 500, response_id=response)]
        USAGE._codex_write_event_cache(path, rows)
        self.cache["codex"][path].update(USAGE._codex_event_metadata(rows))
        records[1]["payload"]["usage"]["output_tokens"] = 600
        self.rollout(path, records)
        result = self.build()
        self.assertEqual(result["samples"], [])
        self.assertTrue(result["partial"])

    def test_large_tool_content_is_bounded_and_cannot_pollute_turn_timing(self):
        path, records = self.single(500)
        records.insert(1, self.native(self.minute - 3, "response_item", type="custom_tool_call_output", output="x" * 300000))
        records.insert(2, self.native(self.minute - 1, "response_item", type="message", role="assistant"))
        self.rollout(path, records)
        sample, = self.build()["samples"]
        self.assertEqual((sample["timing"], sample["milliseconds"]), ("inferred", 3000))

    def test_unreadable_large_record_header_breaks_timing_but_keeps_output(self):
        path, records = self.single(500)
        tool = self.native(self.minute - 3, "response_item", type="custom_tool_call_output", output="x" * 300000)
        records.insert(1, {"payload": tool["payload"], "type": tool["type"], "timestamp": tool["timestamp"]})
        self.rollout(path, records)
        result = self.build()
        self.assertEqual(result["samples"], [])
        self.assertTrue(result["partial"])
        self.assertEqual(result["points"][0]["output"], 500)

    def test_nonstandard_key_order_with_visible_metadata_is_supported(self):
        path, records = self.single(500)
        self.rollout(path, [{"payload": r["payload"], "type": r["type"], "timestamp": r["timestamp"]} for r in records])
        self.assertEqual(self.build()["samples"][0]["timing"], "turn")

    def test_auto_review_is_absent_from_speed_samples_and_model_points(self):
        self.single(500, model="codex-auto-review")
        result = self.build()
        self.assertEqual(result["points"], [])
        self.assertEqual(result["samples"], [])

    def test_duplicate_authoritative_record_does_not_make_a_second_call(self):
        path, records = self.single(500)
        self.rollout(path, [records[0], records[1], records[1], records[2]])
        self.assertEqual(self.build()["samples"][0]["timing"], "turn")

    def test_future_completion_is_not_used_as_a_current_measurement(self):
        path, records = self.single(500)
        records[2]["timestamp"] = datetime.fromtimestamp(self.now + 1, timezone.utc).isoformat()
        self.rollout(path, records)
        self.assertEqual(self.build()["samples"], [])

    def test_native_response_time_must_still_match_the_cached_event(self):
        path, records = self.single(500)
        response = hashlib.sha256(b"response").hexdigest()
        rows = [self.event(self.minute, 500, response_id=response)]
        USAGE._codex_write_event_cache(path, rows)
        self.cache["codex"][path].update(USAGE._codex_event_metadata(rows))
        records[1]["timestamp"] = datetime.fromtimestamp(self.minute - 1, timezone.utc).isoformat()
        self.rollout(path, records)
        self.assertEqual(self.build()["samples"], [])

    def test_oversized_timing_record_is_unavailable_without_changing_tokens(self):
        path, records = self.single(500)
        records[2]["payload"]["last_agent_message"] = "x" * 100000
        self.rollout(path, records)
        result = self.build()
        self.assertTrue(result["partial"])
        self.assertEqual(result["samples"], [])
        self.assertEqual(result["points"][0]["output"], 500)

    def test_collected_source_guard_rejects_rewritten_timing(self):
        path, records = self.single(500)
        entry = self.cache["codex"][path]
        entry["parsed_guard"] = USAGE._codex_offset_guard(path, entry["parsed_size"])
        records[2]["payload"]["duration_ms"] = 6000
        self.rollout(path, records)
        result = self.build()
        self.assertTrue(result["partial"])
        self.assertEqual(result["samples"], [])

    def test_legacy_calls_without_cumulative_totals_remain_separate(self):
        path = self.add("legacy", [self.event(self.minute - 10, 1500), self.event(self.minute, 1200)])
        records = [self.native(self.minute - 35, "event_msg", type="task_started", turn_id="multi")]
        for ts, output in ((self.minute - 10, 1500), (self.minute, 1200)):
            records.extend([
                self.native(ts - 8, "response_item", type="function_call_output"),
                self.native(ts - 5, "response_item", type="message", role="assistant"),
                self.native(ts, "event_msg", type="token_count", info={"last_token_usage": {
                    "input_tokens": 100000, "cached_input_tokens": 80000,
                    "output_tokens": output, "reasoning_output_tokens": 0}}),
            ])
        records.append(self.native(self.minute, "event_msg", type="task_complete", turn_id="multi",
                                   duration_ms=35000, time_to_first_token_ms=1000))
        self.rollout(path, records)
        self.assertEqual([s["timing"] for s in self.build()["samples"]], ["inferred", "inferred"])

    def test_open_turn_uses_a_completed_call_without_turn_timing(self):
        path, records = self.single(1500)
        records.insert(1, self.native(self.minute - 1, "response_item", type="message", role="assistant"))
        self.rollout(path, records[:-1])
        sample, = self.build()["samples"]
        self.assertEqual((sample["timing"], sample["milliseconds"]), ("inferred", 5000))

    def test_repeated_turn_start_does_not_hide_prior_calls(self):
        path, records = self.single(1500)
        second = self.event(self.minute + 2, 1200)
        events = [self.event(self.minute, 1500), second]
        USAGE._codex_write_event_cache(path, events)
        self.cache["codex"][path].update(USAGE._codex_event_metadata(events))
        self.rollout(path, [records[0], records[1],
            self.native(self.minute + 1, "event_msg", type="task_started", turn_id="turn"),
            self.native(self.minute + 2, "token_usage_record", turn_id="turn", response_id="second", usage={
                "input_tokens": 100000, "cached_input_tokens": 80000,
                "output_tokens": 1200, "reasoning_output_tokens": 0}),
            self.native(self.minute + 2, "event_msg", type="task_complete", turn_id="turn",
                        duration_ms=7000, time_to_first_token_ms=1000)])
        self.assertEqual(self.build()["samples"], [])

    def test_turn_and_inferred_timing_use_identical_output_and_duration(self):
        path, records = self.single(800, reasoning=600, duration=10000, first=9000)
        native, = self.build()["samples"]
        records.insert(1, self.native(self.minute - 1, "response_item", type="message", role="assistant"))
        self.rollout(path, records[:-1])
        inferred, = self.build()["samples"]
        self.assertEqual((native["tokens"], native["milliseconds"]), (800, 10000))
        self.assertEqual((inferred["tokens"], inferred["milliseconds"]), (800, 10000))
        self.assertEqual((native["timing"], inferred["timing"]), ("turn", "inferred"))

    def test_single_call_with_tool_wait_cannot_use_whole_turn_duration(self):
        path, records = self.single(1000, duration=30000)
        self.rollout(path, [records[0],
            self.native(self.minute - 25, "response_item", type="function_call"),
            self.native(self.minute - 5, "response_item", type="function_call_output"),
            records[1], records[2]])
        sample, = self.build()["samples"]
        self.assertEqual((sample["timing"], sample["milliseconds"]), ("inferred", 5000))

    def test_delayed_usage_after_next_output_is_ambiguous_not_a_speed(self):
        path, records = self.single(1000, duration=30000)
        self.rollout(path, [records[0],
            self.native(self.minute - 25, "response_item", type="function_call"),
            self.native(self.minute - 10, "response_item", type="function_call_output"),
            self.native(self.minute - 5, "response_item", type="message", role="assistant"),
            records[1], records[2]])
        result = self.build()
        self.assertEqual(result["samples"], [])
        self.assertEqual(result["points"][0]["output"], 1000)

    def test_missing_next_input_does_not_start_at_previous_usage(self):
        rows = [self.event(self.minute - 10, 500), self.event(self.minute, 700)]
        path = self.add("missing-input", rows)
        records = [self.native(self.minute - 20, "event_msg", type="task_started", turn_id="multi")]
        for ts, output in ((self.minute - 10, 500), (self.minute, 700)):
            records += [self.native(ts - 5, "response_item", type="message", role="assistant"),
                self.native(ts, "token_usage_record", turn_id="multi", response_id=str(ts), usage={
                    "input_tokens": 100000, "cached_input_tokens": 80000,
                    "output_tokens": output, "reasoning_output_tokens": 0})]
        self.rollout(path, records)
        sample, = self.build()["samples"]
        self.assertEqual((sample["tokens"], sample["milliseconds"]), (500, 10000))
        self.assertEqual(sum(p["output"] for p in self.build()["points"]), 1200)

    def test_abort_or_turn_context_change_breaks_pending_timing(self):
        for boundary in (self.native(self.minute - 2, "event_msg", type="turn_aborted", turn_id="turn"),
                         self.native(self.minute - 2, "turn_context", turn_id="another")):
            path, records = self.single(500)
            self.rollout(path, [records[0], boundary,
                self.native(self.minute - 1, "response_item", type="message", role="assistant"),
                records[1], records[2]])
            self.assertEqual(self.build()["samples"], [])

    def test_completed_turn_cannot_supply_start_to_an_unstarted_request(self):
        path, records = self.single(500)
        events = [self.event(self.minute, 500), self.event(self.minute + 5, 700)]
        USAGE._codex_write_event_cache(path, events)
        self.cache["codex"][path].update(USAGE._codex_event_metadata(events))
        self.rollout(path, [*records,
            self.native(self.minute + 1, "response_item", type="message", role="assistant"),
            self.native(self.minute + 5, "token_usage_record", response_id="second", usage={
                "input_tokens": 100000, "cached_input_tokens": 80000,
                "output_tokens": 700, "reasoning_output_tokens": 0})])
        sample, = self.build()["samples"]
        self.assertEqual(sample["tokens"], 500)
        self.assertEqual(sum(p["output"] for p in self.build()["points"]), 1200)

    def test_mailbox_arrival_is_not_proof_of_request_start(self):
        for recipient, expected_count in (("/root", 0), ("/root/worker", 1)):
            path, records = self.single(500, duration=60000)
            self.rollout(path, [self.native(self.minute - 61, "session_meta", agent_path="/root"),
                records[0],
                self.native(self.minute - 10, "response_item", type="agent_message", recipient=recipient),
                self.native(self.minute - 1, "response_item", type="message", role="assistant"),
                records[1], records[2]])
            self.assertEqual(len(self.build()["samples"]), expected_count)

    def test_system_developer_user_and_new_tool_results_can_anchor_inference(self):
        inputs = [dict(type="message", role=role) for role in ("system", "developer", "user")]
        inputs.append(dict(type="new_tool_output"))
        for payload in inputs:
            path, records = self.single(500)
            self.rollout(path, [self.native(self.minute - 10, "response_item", **payload),
                self.native(self.minute - 1, "response_item", type="message", role="assistant"), records[1]])
            sample, = self.build()["samples"]
            self.assertEqual((sample["timing"], sample["milliseconds"]), ("inferred", 10000))

    def test_conflicting_native_duration_falls_back_only_with_request_evidence(self):
        for output_item in (False, True):
            path, records = self.single(500)
            records[2]["payload"]["duration_ms"] = 40000
            if output_item:
                records.insert(1, self.native(self.minute - 1, "response_item", type="message", role="assistant"))
            self.rollout(path, records)
            samples = self.build()["samples"]
            self.assertEqual(len(samples), int(output_item))
            if output_item:
                self.assertEqual((samples[0]["timing"], samples[0]["milliseconds"]), ("inferred", 5000))

    def test_steering_or_backwards_tool_time_does_not_shorten_a_response(self):
        boundaries = [self.native(self.minute - 1, "event_msg", type="user_message"),
                      self.native(self.minute - 1, "response_item", type="message", role="user"),
                      self.native(self.minute - 4, "response_item", type="function_call_output")]
        for boundary in boundaries:
            path, records = self.single(500)
            self.rollout(path, [records[0],
                self.native(self.minute - 3, "response_item", type="message", role="assistant"),
                boundary, records[1], records[2]])
            self.assertEqual(self.build()["samples"], [])

    def test_metric_contract_is_explicit_even_before_cache_is_ready(self):
        self.assertEqual(self.build()["metric"], "request_output_v1")
        result = USAGE.build_codex_output_rate(now_epoch=self.now, _cache={})
        self.assertFalse(result["ready"])
        self.assertEqual(result["metric"], "request_output_v1")

    def test_malformed_native_duration_preserves_independent_request_inference(self):
        path, records = self.single(500)
        records[2]["payload"]["duration_ms"] = {"invalid": "duration"}
        records.insert(1, self.native(self.minute - 1, "response_item", type="message", role="assistant"))
        self.rollout(path, records)
        sample, = self.build()["samples"]
        self.assertEqual((sample["timing"], sample["milliseconds"]), ("inferred", 5000))

    def test_nonobject_critical_payload_breaks_timing_without_changing_tokens(self):
        path, records = self.single(500)
        broken = self.native(self.minute - 2, "turn_context")
        broken["payload"] = []
        self.rollout(path, [records[0], broken, records[1], records[2]])
        result = self.build()
        self.assertTrue(result["partial"])
        self.assertEqual(result["samples"], [])
        self.assertEqual(result["points"][0]["output"], 500)


class CodexOutputSeriesTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Native Swift model runs on macOS")
    def test_swift_model_filter_weighted_request_speed_and_timing_sources(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "codex-output-check"
            subprocess.run([
                "swiftc", "-parse-as-library", "-module-cache-path", str(Path(tmp) / "modules"),
                str(ROOT / "Tokei/Sources/Tokei/CodexOutputRate.swift"),
                str(ROOT / "Tokei/Sources/Tokei/L10n.swift"),
                str(ROOT / "tests/swift/CodexOutputRateCheck.swift"), "-o", str(binary),
            ], check=True, cwd=ROOT)
            result = subprocess.run([str(binary)], capture_output=True, text=True, check=True)
            self.assertIn("codex output rate checks passed", result.stdout)


if __name__ == "__main__":
    unittest.main()

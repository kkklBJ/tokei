#!/usr/bin/env python3
"""Offline migration replay over a private snapshot; never targets live state.

Snapshot format is produced by the migration freeze step. Reports contain only
aggregate counters, model identifiers and hashed source identities, not dialogue.
"""
import argparse
import inspect
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import time
from datetime import date, datetime, timezone
from unittest import mock


def clone(src, dst):
    dst.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(['/bin/cp', '-cR', str(src), str(dst)], check=True)


def load_usage(script, user_root, captured):
    original = os.path.expanduser
    def expand(path):
        value = os.fspath(path)
        if value == '~':
            return str(user_root)
        if value.startswith('~/'):
            return str(user_root / value[2:])
        return original(value)
    with mock.patch('os.path.expanduser', side_effect=expand), mock.patch('sys.dont_write_bytecode', True):
        spec = importlib.util.spec_from_file_location('replay_' + user_root.parent.name, script)
        usage = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(usage)
    class FrozenDatetime(datetime):
        @classmethod
        def now(cls, tz=None):
            return cls.fromtimestamp(captured, tz)
    class FrozenDate(date):
        @classmethod
        def today(cls):
            return FrozenDatetime.now().date()
    usage.datetime, usage.date = FrozenDatetime, FrozenDate
    usage.fetch_codex_live_limits = lambda: None
    usage._codex_is_custom_provider = lambda: False
    usage._replay_expand_user = expand
    return usage


def digest_path(path):
    return hashlib.sha256(os.path.normcase(os.path.realpath(path)).encode()).hexdigest()


def remap_ledger_source_paths(state, paths):
    """Keep path-based source identities stable when relocating a replay.

    Logical session IDs stay unchanged. Only hashes of exact relocated paths
    change, matching ledger_reconcile's production identity calculation.
    """
    path = state/'ledger.json'
    ledger = json.loads(path.read_text())
    identities = {hashlib.sha256(old.encode()).hexdigest():
                  hashlib.sha256(new.encode()).hexdigest()
                  for old, new in paths.items()}
    changed = 0
    for days in ledger.get('tools', {}).values():
        for day in days.values():
            sources = day.get('_sources', {})
            for old in list(sources):
                new = identities.get(old, old)
                if new == old:
                    continue
                if new in sources:
                    raise RuntimeError('Relocated ledger source identity collision')
                sources[new] = sources.pop(old)
                changed += 1
    path.write_text(json.dumps(ledger, separators=(',', ':')))
    return changed


def prepare(snapshot, case, group, source_home=None):
    source_home = source_home or Path.home()
    home = case/'user'
    home.mkdir(parents=True)
    clone(snapshot/'state', home/'.tokei')
    state = home/'.tokei'
    cache = json.loads((state/'cache/scan_cache.json').read_text())
    manifest = json.loads((snapshot/'source-manifest.json').read_text())
    sources = {item['original']: item for item in manifest['sources']}
    mapped = {}
    all_paths = {}
    for original, entry in cache.get('codex', {}).items():
        marker = '/.codex/'
        if marker not in original or original not in sources:
            raise RuntimeError('Cached source missing from frozen source manifest')
        target = home/'.codex'/original.split(marker, 1)[1]
        clone(snapshot/sources[original]['snapshot'], target)
        if group == 'A':
            boundary = entry.get('parsed_size')
            if boundary is not None:
                with target.open('r+b') as handle:
                    handle.truncate(int(boundary))
        # Preserve the published cache while moving physical paths into isolation.
        try:
            mtime = int(str(entry['sig']).split(':')[0])
            os.utime(target, ns=(mtime, mtime))
        except (ValueError, KeyError):
            pass
        previous = state/'cache/scan_cache.json.codex-events'/(digest_path(original)+'.jsonl')
        remapped = state/'cache/scan_cache.json.codex-events'/(digest_path(target)+'.jsonl')
        if previous.exists() and previous != remapped:
            shutil.copyfile(previous, remapped)
            previous.unlink()
        mapped[original] = str(target)
        all_paths[original] = str(target)
        st = target.stat()
        entry['file_id'] = f'{st.st_dev}:{st.st_ino}'
        entry['sig'] = f'{st.st_mtime_ns}:{st.st_size}'
    if group == 'B':
        for original, item in sources.items():
            if original not in mapped:
                target = home/'.codex'/original.split('/.codex/', 1)[1]
                clone(snapshot/item['snapshot'], target)
                all_paths[original] = str(target)
    cache['codex'] = {mapped[p]: entry for p, entry in cache.get('codex', {}).items()}
    for entry in cache['codex'].values():
        if 'dedupe_peers' in entry:
            entry['dedupe_peers'] = [mapped.get(p, p) for p in entry['dedupe_peers']]
    extra_path = snapshot/'extra-source-manifest.json'
    if extra_path.exists():
        extra = json.loads(extra_path.read_text())
        extra_map = {}
        for item in extra['sources']:
            target = home/Path(item['original']).relative_to(source_home)
            clone(snapshot/item['snapshot'], target)
            os.utime(target, ns=(item['mtime_ns'],item['mtime_ns']))
            extra_map[item['original']] = str(target)
        all_paths.update(extra_map)
        def remap(value):
            if isinstance(value, dict):
                return {extra_map.get(k,k):remap(v) for k,v in value.items()}
            if isinstance(value, list):
                return [remap(v) for v in value]
            return value
        for tool in list(cache):
            if tool not in ('codex','deepseek_harness'):
                cache[tool] = remap(cache[tool])
    def relocate(value, origin, destination):
        try:
            relative = Path(value).relative_to(origin)
        except ValueError:
            return value
        if '..' in relative.parts:
            raise ValueError('snapshot path escapes its home')
        return str(destination / relative)

    cache['deepseek_harness'] = {
        relocate(p, source_home / '.tokei', state): entry
        for p, entry in cache.get('deepseek_harness', {}).items()}
    relocated = remap_ledger_source_paths(state, all_paths)
    print(json.dumps({'relocated_path_source_identities': relocated}), flush=True)
    (state/'cache/scan_cache.json').write_text(json.dumps(cache, separators=(',', ':')))
    config_path = state/'config.json'
    config = json.loads(config_path.read_text()) if config_path.exists() else {}
    def isolated_settings(value):
        if isinstance(value, dict):
            return {key:isolated_settings(item) for key,item in value.items()}
        if isinstance(value, list):
            return [isolated_settings(item) for item in value]
        if isinstance(value, str):
            return relocate(value, '~' if value.startswith('~') else source_home, home)
        return value
    config = isolated_settings(config)
    config['auto_pricing_enabled'] = False
    config_path.write_text(json.dumps(config))
    return home, manifest['captured_epoch']


def freeze_prices(old, candidate_home, cache):
    path = candidate_home/'.tokei/pricing_overrides.json'
    override = json.loads(path.read_text()) if path.exists() else {}
    models, aliases = override.setdefault('models', {}), override.setdefault('aliases', {})
    names = {m for day in old._load_ledger().get('tools', {}).get('codex', {}).values()
             for m in day.get('models', {})}
    for entry in cache.get('codex', {}).values():
        names.update(m for day in entry.get('days', {}).values() for m in day.get('models', {}))
    resolved = {}
    for model in sorted(names):
        if old._codex_is_unmetered_model(model):
            continue
        priced = model if old._has_known_price(model) else 'openai/gpt-5.5'
        identity = old._pricing_id(priced)
        price = old._raw_price(priced)
        if not identity:
            continue
        # Exact old effective values, using production override/alias parsing.
        models.setdefault(identity, dict(price))
        if priced == model:
            aliases.setdefault(model, identity)
        resolved[model] = {'resolved': identity, 'price': price}
    path.write_text(json.dumps(override, indent=2))
    return resolved


def canonical_days(tools, name):
    def one(day):
        fields = ('in','cached','out','cr','cw','reason','cost','cost_cny')
        return {**{k: day.get(k, 0) for k in fields},
                'models': {m:{k:v.get(k, 0) for k in fields}
                           for m,v in day.get('models', {}).items()}}
    return {k:one(v) for k,v in tools.get(name, {}).items()}


def run(usage):
    started = time.perf_counter()
    # Use the actual collector transaction, including pricing-cache commit and
    # ledger/cache finalization. Partial scan calls are not a full refresh.
    with mock.patch('os.path.expanduser', side_effect=usage._replay_expand_user):
        if 'local_only' in inspect.signature(usage.compute).parameters:
            result = usage.compute(local_only=True)
        else:
            result = usage.compute()
    tools = usage._load_ledger()['tools']
    codex = result['codex']
    deepseek = result['deepseek_harness']
    return {'seconds':time.perf_counter()-started,
            'codex_days':canonical_days(tools,'codex'),
            'reserve_days':canonical_days(tools,'codex_reserve'),
            'deepseek_days':canonical_days(tools,'deepseek_harness'),
            'all_tools_days':{name:canonical_days(tools,name) for name in tools},
            'coverage_incomplete_days':[d for d,v in tools.get('codex', {}).items()
                                        if v.get('_coverage_incomplete')],
            'ranges': {k: {f:v.get(f,0) for f in ('in','cached','out','reason','cost','cost_cny')}
                       for k,v in codex['ranges'].items()},
            'deepseek_ranges': {k:{f:v.get(f,0) for f in ('in','out','cr','cost','cost_cny')}
                                for k,v in deepseek['ranges'].items()}}


def compare(left, right):
    differences=[]
    def walk(a,b,path):
        if isinstance(a,dict) and b == 0: b = {}
        if isinstance(b,dict) and a == 0: a = {}
        if isinstance(a,dict) and isinstance(b,dict):
            for key in sorted(a.keys() | b.keys()):walk(a.get(key,0),b.get(key,0),path+[key])
        elif isinstance(a,(int,float)) and isinstance(b,(int,float)):
            tolerance=max(1e-8,abs(a)*1e-12) if any('cost' in str(p) for p in path) else 0
            if abs(a-b)>tolerance:differences.append({'path':path,'old':a,'new':b})
        elif a!=b:differences.append({'path':path,'old':a,'new':b})
    for key in ('all_tools_days','ranges','deepseek_ranges'):
        walk(left[key],right[key],[key])
    return differences


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--root',type=Path,required=True)
    parser.add_argument('--group',choices=('A','B'),required=True)
    parser.add_argument('--run-id',default='')
    parser.add_argument('--snapshot',type=Path)
    parser.add_argument('--source-home', type=Path, default=Path.home(),
                        help='Original home directory if the snapshot came from another account')
    parser.add_argument('--candidate-script',type=Path)
    args=parser.parse_args();root=args.root.resolve()
    source_home = args.source_home
    if not source_home.is_absolute() or source_home == Path('/') or '..' in source_home.parts:
        parser.error('--source-home must be an absolute home directory')
    private_homes = {Path.home().resolve(), source_home.resolve()}
    snapshot=(args.snapshot or root/'backup/snapshot-T').resolve()
    candidate_script=(args.candidate_script or root/'worktree/usage.30s.py').resolve()
    candidate_sha=hashlib.sha256(candidate_script.read_bytes()).hexdigest()
    experiment=root/'experiments'/args.run_id/args.group
    if experiment.exists():raise RuntimeError('Experiment already exists; preserve prior evidence and choose a new root')
    old_home,captured=prepare(snapshot,experiment/'old',args.group,source_home)
    new_home,_=prepare(snapshot,experiment/'candidate',args.group,source_home)
    old=load_usage(root/'baseline-source/usage.30s.py',old_home,captured)
    old_cache=old._load_scan_cache()
    mapping=freeze_prices(old,new_home,old_cache)
    new=load_usage(candidate_script,new_home,captured)
    reports=root/'reports'/args.run_id;reports.mkdir(parents=True,exist_ok=True)
    # Enforce the isolation claim, including accidental writes from imported code.
    allowed=[experiment.resolve(),reports.resolve()]
    code_dirs=[(root/'baseline-source').resolve(),candidate_script.parent]
    escaped_reads=[]
    def audit(event,values):
        if event=='socket.connect':raise RuntimeError('Network forbidden in replay')
        if event=='subprocess.Popen' and not str(values[0]).endswith('/zstd'):
            raise RuntimeError('External helper forbidden in replay')
        paths=[]
        if event=='open' and isinstance(values[0],(str,bytes,os.PathLike)):
            mode=values[1] or '';flags=values[2]
            if any(c in mode for c in 'wax+') or flags & (os.O_WRONLY|os.O_RDWR|os.O_CREAT|os.O_TRUNC):paths=[values[0]]
            else:
                p=Path(os.fsdecode(values[0])).resolve()
                if (any(p.is_relative_to(base) for base in private_homes)
                        and not any(p.is_relative_to(a) for a in allowed+code_dirs)):
                    escaped_reads.append(hashlib.sha256(str(p).encode()).hexdigest())
                    raise RuntimeError('Read escaped frozen inputs')
        elif event=='os.scandir' and isinstance(values[0],(str,bytes,os.PathLike)):
            p=Path(os.fsdecode(values[0])).resolve()
            if (any(p.is_relative_to(base) for base in private_homes)
                    and not any(p.is_relative_to(a) for a in allowed+code_dirs)):
                escaped_reads.append(hashlib.sha256(str(p).encode()).hexdigest())
                raise RuntimeError('Directory read escaped frozen inputs')
        elif event in ('os.remove','os.rmdir','os.mkdir','os.chmod','os.utime'):paths=[values[0]]
        elif event in ('os.rename','os.replace'):paths=list(values[:2])
        for path in paths:
            p=Path(os.fsdecode(path)).resolve()
            if not any(p.is_relative_to(a) for a in allowed):raise RuntimeError('Write escaped replay directories')
    sys.addaudithook(audit)
    with mock.patch('time.time',return_value=captured):
        baseline=run(old)
        (reports/(args.group+'-old.json')).write_text(json.dumps(baseline,indent=2))
        candidate=run(new)
        (reports/(args.group+'-candidate.json')).write_text(json.dumps(candidate,indent=2))
        differences=compare(baseline,candidate)
        summary={'group':args.group,'baseline_seconds':baseline['seconds'],
                 'candidate_seconds':candidate['seconds'],'differences':differences,
                 'baseline_sha256':hashlib.sha256((root/'baseline-source/usage.30s.py').read_bytes()).hexdigest(),
                 'candidate_sha256':candidate_sha,
                 'source_manifest_sha256':hashlib.sha256((snapshot/'source-manifest.json').read_bytes()).hexdigest(),
                 'state_manifest_sha256':hashlib.sha256((snapshot/'state-manifest.json').read_bytes()).hexdigest(),
                 'coverage_incomplete_days':candidate['coverage_incomplete_days'],
                 'escaped_read_attempts':escaped_reads,
                 'effective_price_models':len(mapping),'formal_overrides_sha256':hashlib.sha256(
                     (new_home/'.tokei/pricing_overrides.json').read_bytes()).hexdigest()}
        (reports/(args.group+'-diff.json')).write_text(json.dumps(summary,indent=2))
        assert not escaped_reads, 'Replay attempted to read live user data; inspect hashed read evidence'
        assert hashlib.sha256(candidate_script.read_bytes()).hexdigest()==candidate_sha, 'Script changed during replay'
    print(json.dumps({k:v for k,v in summary.items() if k!='differences'}))
    print('historical_differences',len(differences))
    if differences:
        print(json.dumps(differences[:12],ensure_ascii=False))

if __name__=='__main__':main()

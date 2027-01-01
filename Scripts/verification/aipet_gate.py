#!/usr/bin/env python3
"""aipet_gate — required-test accounting gate for `usagecore-tests` (WS0-P verification foundation).

Python stdlib only, Python >= 3.9. Run with `python3 -I` so no module can be shadowed from the working directory.

Subcommands
  run         formal execution. Has NO negative-control options. It is the only path that can yield acceptance, and
              only as the live result of a trusted invocation: its output files are a record, not a credential.
  nc-run      negative-control execution (substituted binary, overridden nonce, injected env, stale results,
              resource drift, forced timeout, reused build). Always run_class=negative-control and
              acceptance=NOT_ACCEPTANCE; it reports whether the EXPECTED rejection mechanism fired.
  revalidate  diagnostic inspection: are the recorded files of one run directory mutually consistent? Always
              acceptance=NOT_ACCEPTANCE. Every hash it checks comes from that same directory, so agreement shows
              consistency, never origin. Its output lists the checks that ran for this record and what stays a claim.

Exit status: 0 has exactly one meaning, formal acceptance PASS, and only `run` returns it.
  1  not accepted / not consistent / expected rejection did not fire      2  usage error
  3  run: execution PASS, acceptance is the owner's decision (bootstrap)
  4  revalidate: consistent record of a formal PASS run (diagnostic only)
  5  nc-run: the run was rejected by every pre-declared mechanism

Verdict lattice: PASS < INCOMPLETE < FAIL < INVALID. Every reason code has a state in REASON_STATE; an unknown
code is INVALID (fail closed). See docs/verification/VERIFICATION-GATE.md for what PASS does and does NOT mean.
Not guaranteed (by design): the tested process can forge its own records (same-process forgery: it can read the
nonce and the results path); tests whose assertions are trivially true are not detected; an oracle is not proven
to match the product contract; pre-build scope checks are not a sandbox; identities are compared before and after
the run, so a change reverted before the test process exits is not seen; a descendant process that leaves the
test binary's process group (setpgid/setsid) is not contained by the gate.

Which inputs a candidate changes is decided from git's own record of two commits (exact path, mode, type and object
id), never by looking names up on a filesystem: macOS finds Scripts/verification under other spellings too.
"""
import argparse
import collections
import datetime
import fnmatch
import hashlib
import json
import os
import platform
import re
import secrets
import signal
import subprocess
import sys
import traceback
import unicodedata

GATE_VERSION = 'aipet-gate/5'
POLICY_SCHEMA = 'aipet-gate-policy/1'
GATE_SCHEMA, MANIFEST_SCHEMA = 'aipet-gate-result/1', 'aipet-gate-manifest/1'  # GATE.json, run-manifest.json
INSPECTION_SCHEMA = 'aipet-gate-inspection/1'                                  # REVALIDATION.json
RECORD_VERSION = 2
TRUST_MODES = ('base-controlled', 'bootstrap', 'trusted-ref')
EXIT_ACCEPTED, EXIT_NOT_ACCEPTED, EXIT_OWNER_DECISION, EXIT_RECORD_CONSISTENT, EXIT_NC_REJECTED = 0, 1, 3, 4, 5
SEVERITY = {'PASS': 0, 'INCOMPLETE': 1, 'FAIL': 2, 'INVALID': 3}
_TABLE = {
    'INVALID': '''GATE_INTERNAL_ERROR UNKNOWN_REASON_CODE POLICY_INVALID POLICY_NOT_TRUSTED GATE_NOT_BASE
        BOOTSTRAP_NOT_APPLICABLE GATE_NOT_CANDIDATE TRUSTED_REF_MISMATCH TOOL_DISCOVERY_FAILED BASE_NOT_RESOLVED CANDIDATE_NOT_GIT CANDIDATE_NOT_CLEAN
        BUILD_NOT_CLEAN BUILD_FAILED BUILD_OUTPUT_UNEXPECTED BUILD_MUTATED_CANDIDATE CANDIDATE_MUTATED
        RESOURCE_SOURCE_MISMATCH RESOURCE_DRIFT RUNTIME_RESOURCE_PATH BINARY_CHANGED_DURING_RUN RESULTS_PREEXISTING
        RESULTS_OVERSIZE STDOUT_OVERSIZE RECORD_MALFORMED RECORD_DUPLICATE_KEY RECORD_TYPE RECORD_RANGE
        RECORD_VERSION RECORD_UNKNOWN_KIND RECORD_MISSING_KEY RECORD_UNEXPECTED_KEY RECORD_IDENTITY
        RECORD_INCONSISTENT RECORD_SEQUENCE RECORD_AFTER_END DUPLICATE_START DUPLICATE_TERMINAL NONCE_MISMATCH
        PID_MISMATCH PPID_MISMATCH EXE_PATH_MISMATCH EXE_SELF_REPORT_MISMATCH ENV_FORBIDDEN EXIT_MISMATCH
        STDOUT_UNDECODABLE STDOUT_DUPLICATE_TERMINAL STDOUT_AFTER_TERMINAL STDOUT_TERMINAL_FORM STDOUT_MISMATCH
        CHANNEL_MISMATCH DUPLICATE_EXECUTION UNEXPECTED_EXECUTION DISCOVERY_DISAGREEMENT REGISTRATION_UNPARSED
        REGISTRATION_TARGET_UNRESOLVED EVIDENCE_HASH_MISMATCH ORIGINAL_EVIDENCE_INVALID RECORD_SCHEMA_MALFORMED
        ORIGINAL_RECORDS_DISAGREE EVIDENCE_INVENTORY_INVALID REASON_RECORD_INVALID VERDICT_RECORD_INCONSISTENT
        REASONS_NOT_REPRODUCED RECORDED_FACTS_CONTRADICT''',
    'FAIL': '''REQUIRED_FAILED CONDITIONAL_FAILED REQUIRED_NOT_REGISTERED TEST_IDENTITY_CHANGED
        DUPLICATE_REGISTRATION REGISTRATION_NAME_MISMATCH SUITE_CLASS_MISMATCH UNREGISTERED_DECLARED_TEST''',
    'INCOMPLETE': '''RESULTS_MISSING NO_START NO_TERMINAL CRASHED_IN_TEST RECORD_TRUNCATED STDOUT_TRUNCATED
        STDOUT_NO_TERMINAL REQUIRED_NOT_EXECUTED REQUIRED_SKIPPED REQUIRED_VACUOUS CONDITIONAL_VACUOUS
        IMPLICIT_SKIP_MARKER TIMEOUT BUILD_INPUT_CHANGED TRACKED_SYMLINK PROTECTED_PATH_CHANGED
        LEFTOVER_PROCESSES CONTAINMENT_UNVERIFIED RECORD_SCHEMA_UNSUPPORTED EVIDENCE_MISSING NO_EXECUTION_EVIDENCE
        EXE_RESOLUTION_UNRECORDED''',
    'INFO': '''CONDITIONAL_SKIPPED CONDITIONAL_EXECUTED BOOTSTRAP_SELF_INTRODUCED_GATE
        BOOTSTRAP_PROTECTED_PATHS''',
}
REASON_STATE = {code: state for state, codes in _TABLE.items() for code in codes.split()}
# Pre-build rejections (V-G10): nothing candidate-controlled (build script, manifest, binary) is executed after
# these. They cover every source-surface and registration-inventory violation that the trees alone reveal.
STOP_BEFORE_BUILD = {'POLICY_INVALID', 'POLICY_NOT_TRUSTED', 'GATE_NOT_BASE', 'BOOTSTRAP_NOT_APPLICABLE', 'GATE_NOT_CANDIDATE',
                     'TRUSTED_REF_MISMATCH', 'TOOL_DISCOVERY_FAILED', 'BASE_NOT_RESOLVED', 'CANDIDATE_NOT_GIT', 'CANDIDATE_NOT_CLEAN',
                     'BUILD_NOT_CLEAN', 'BUILD_INPUT_CHANGED', 'TRACKED_SYMLINK', 'REGISTRATION_UNPARSED',
                     'PROTECTED_PATH_CHANGED', 'REQUIRED_NOT_REGISTERED', 'TEST_IDENTITY_CHANGED', 'SUITE_CLASS_MISMATCH',
                     'DUPLICATE_REGISTRATION', 'REGISTRATION_NAME_MISMATCH'}
# Post-build, pre-execution rejections: the built artifact or its test symbols already violate the contract, so the
# test binary is not executed.
STOP_BEFORE_EXECUTION = {'BUILD_MUTATED_CANDIDATE', 'RUNTIME_RESOURCE_PATH', 'RESOURCE_SOURCE_MISMATCH',
                         'REGISTRATION_TARGET_UNRESOLVED', 'UNREGISTERED_DECLARED_TEST', 'DISCOVERY_DISAGREEMENT'}
INFRASTRUCTURE = {'TOOL_DISCOVERY_FAILED', 'BASE_NOT_RESOLVED', 'GATE_INTERNAL_ERROR'}  # no scope decision was completed: not a scope rejection
# Every reason that ends a run after the build started and before the test binary was executed.
BUILD_STAGE = STOP_BEFORE_EXECUTION | {'BUILD_FAILED', 'BUILD_OUTPUT_UNEXPECTED', 'TOOL_DISCOVERY_FAILED', 'RESULTS_PREEXISTING'}
# `revalidate` tells apart what a reason rests on. These follow from facts the gate observed and wrote down; nothing in the
# directory shows that the observation was made. Every other re-derived reason follows from the ledger and stdout bytes, read
# against the recorded expectations.
FACT_REASONS = {'TIMEOUT', 'LEFTOVER_PROCESSES', 'CONTAINMENT_UNVERIFIED', 'BINARY_CHANGED_DURING_RUN', 'RESOURCE_DRIFT',
                'CANDIDATE_MUTATED', 'BOOTSTRAP_SELF_INTRODUCED_GATE', 'EVIDENCE_MISSING'}
FACT_DETAILS = {'CANDIDATE_MUTATED': ['candidate tree changed during execution'],  # the fact alone yields the reason, with this text
                'BOOTSTRAP_SELF_INTRODUCED_GATE': ['gate and policy come from the candidate; acceptance needs owner decision']}
CLAIM_REASONS = {'GATE_INTERNAL_ERROR', 'BOOTSTRAP_PROTECTED_PATHS'}  # nothing recorded can confirm or refute these
MANDATORY_EVIDENCE = ('results.jsonl', 'stdout.txt', 'stderr.txt')
SAFE_PATH = '/usr/bin:/bin:/usr/sbin:/sbin'
GATE_TOOLS = ('swift-demangle', 'nm')
VERIFICATION = 'Scripts/verification'
GATE_FILE, POLICY_FILE = VERIFICATION + '/aipet_gate.py', VERIFICATION + '/policy.json'
IDENT = re.compile(r'[A-Za-z_][A-Za-z0-9_]*\Z')
NONCE_RE = re.compile(r'[0-9a-f]{32}\Z')
SHA256_RE = re.compile(r'[0-9a-f]{64}\Z')
OID_RE = re.compile(r'(?:[0-9a-f]{40}|[0-9a-f]{64})\Z')
INT_MAX = 2 ** 63 - 1
MAX_DETAILS = 40
# Every recorded file is read up to this many bytes plus one, so an oversized file costs bounded memory. No policy limit
# may exceed it: a file longer than its limit then still reads as longer than the limit, and stays a rejection.
EVIDENCE_READ_CAP = 4 << 20


class GateError(Exception):
    """A classified, deterministic rejection raised from deep inside parsing/validation."""

    def __init__(self, code, detail):
        Exception.__init__(self, f'{code}: {detail}')
        self.code, self.detail = code, detail


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')


def sha256_bytes(b):
    return hashlib.sha256(b).hexdigest()


def sha256_file(p):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def add(reasons, code, detail):
    lst = reasons.setdefault(code, [])
    if len(lst) < MAX_DETAILS:  # details only describe: how many are listed never changes the verdict
        lst.append(str(detail)[:400])
    elif len(lst) == MAX_DETAILS:
        lst.append('…(truncated)')


def verdict_of(reasons):
    """V-G4: the state comes only from REASON_STATE; an unknown code fails closed as INVALID."""
    v = 'PASS'
    for code in reasons:
        s = REASON_STATE.get(code, 'INVALID')
        if s != 'INFO' and SEVERITY[s] > SEVERITY[v]:
            v = s
    return v


def unknown_codes(reasons):
    return sorted(c for c in reasons if c not in REASON_STATE)


def worst(*verdicts):
    return max(verdicts, key=lambda v: SEVERITY[v])


# ---------------------------------------------------------------- strict JSON (V-G1)
def _pairs(pairs):
    d = {}
    for k, v in pairs:
        if k in d:  # escaped spellings ("c\\u006fst") are decoded before this hook, so equivalents collide here
            raise GateError('RECORD_DUPLICATE_KEY', k)
        d[k] = v
    return d


def _reject_constant(name):
    raise GateError('RECORD_MALFORMED', f'non-finite constant {name}')


def _reject_float(text):
    raise GateError('RECORD_TYPE', f'non-integer number {text}')


def strict_loads(raw):
    """raw: bytes or str of one JSON document. Rejects duplicate keys, NaN/Infinity, any float literal, bad UTF-8."""
    if isinstance(raw, bytes):
        try:
            raw = raw.decode('utf-8')
        except UnicodeDecodeError as e:
            raise GateError('RECORD_MALFORMED', f'invalid UTF-8 ({e.reason})')
    try:
        return json.loads(raw, object_pairs_hook=_pairs, parse_constant=_reject_constant, parse_float=_reject_float)
    except GateError:
        raise
    except (ValueError, RecursionError) as e:
        raise GateError('RECORD_MALFORMED', f'not JSON ({type(e).__name__})')


def is_int(x):
    return type(x) is int  # bool is a subclass of int and is rejected here


def is_count(x):
    return is_int(x) and 0 <= x <= INT_MAX


SCHEMA = {  # kind -> (required keys, optional keys)
    'start': ({'v', 'kind', 'nonce', 'seq', 'pid', 'ppid', 'exe', 'exe_sha256', 'bench_env'}, set()),
    'begin': ({'v', 'kind', 'nonce', 'seq', 'suite', 'test'}, set()),
    'result': ({'v', 'kind', 'nonce', 'seq', 'suite', 'test', 'status', 'assertions', 'failures'}, {'skip_reason'}),
    'end': ({'v', 'kind', 'nonce', 'seq', 'tests', 'assertions', 'failures', 'verdict'}, set()),
}


def check_record(o, idx, nonce):
    """Returns a list of (code, detail). Empty list == structurally valid record."""
    errs = []
    if not isinstance(o, dict):
        return [('RECORD_MALFORMED', f'line {idx}: not an object')]
    kind = o.get('kind')
    if type(kind) is not str or kind not in SCHEMA:
        return [('RECORD_UNKNOWN_KIND', f'line {idx}: kind={kind!r}')]
    req, opt = SCHEMA[kind]
    for k in sorted(req - set(o)):
        errs.append(('RECORD_MISSING_KEY', f'line {idx} {kind}: {k}'))
    for k in sorted(set(o) - req - opt):
        errs.append(('RECORD_UNEXPECTED_KEY', f'line {idx} {kind}: {k}'))
    if errs:
        return errs
    if not is_int(o['v']):
        errs.append(('RECORD_TYPE', f'line {idx}: v'))
    elif o['v'] != RECORD_VERSION:
        errs.append(('RECORD_VERSION', f'line {idx}: v={o["v"]}'))
    if type(o['nonce']) is not str or not NONCE_RE.match(o['nonce']):
        errs.append(('RECORD_TYPE', f'line {idx}: nonce format'))
    elif o['nonce'] != nonce:
        errs.append(('NONCE_MISMATCH', f'line {idx}'))
    if not is_count(o['seq']):
        errs.append(('RECORD_TYPE', f'line {idx}: seq'))
    elif o['seq'] != idx:
        errs.append(('RECORD_SEQUENCE', f'line {idx}: seq={o["seq"]}'))
    if kind == 'start':
        for k in ('pid', 'ppid'):
            if not is_int(o[k]):
                errs.append(('RECORD_TYPE', f'line {idx}: {k}'))
            elif not 0 < o[k] <= INT_MAX:
                errs.append(('RECORD_RANGE', f'line {idx}: {k}={o[k]}'))
        for k in ('exe', 'exe_sha256'):
            if type(o[k]) is not str:
                errs.append(('RECORD_TYPE', f'line {idx}: {k}'))
        if type(o['bench_env']) is not bool:
            errs.append(('RECORD_TYPE', f'line {idx}: bench_env'))
    if kind in ('begin', 'result'):
        for k in ('suite', 'test'):
            if type(o[k]) is not str:
                errs.append(('RECORD_TYPE', f'line {idx}: {k}'))
            elif not IDENT.match(o[k]):
                errs.append(('RECORD_IDENTITY', f'line {idx}: {k}={o[k][:60]!r}'))
    if kind in ('result', 'end'):
        for k in ('assertions', 'failures') + (('tests',) if kind == 'end' else ()):
            if not is_int(o[k]):
                errs.append(('RECORD_TYPE', f'line {idx}: {k}'))
            elif not is_count(o[k]):
                errs.append(('RECORD_RANGE', f'line {idx}: {k}={o[k]}'))
    if kind == 'result':
        st = o['status']
        if type(st) is not str or st not in ('pass', 'fail', 'skip'):
            errs.append(('RECORD_TYPE', f'line {idx}: status={st!r}'))
        elif is_count(o['failures']):
            if (st == 'fail') != (o['failures'] > 0):
                errs.append(('RECORD_INCONSISTENT', f'line {idx}: status={st} failures={o["failures"]}'))
            if (st == 'skip') != ('skip_reason' in o):
                errs.append(('RECORD_INCONSISTENT', f'line {idx}: status={st} skip_reason present={"skip_reason" in o}'))
        if 'skip_reason' in o and (type(o['skip_reason']) is not str or len(o['skip_reason']) > 4096):
            errs.append(('RECORD_TYPE', f'line {idx}: skip_reason'))
    if kind == 'end':
        vd = o['verdict']
        if type(vd) is not str or vd not in ('PASS', 'FAIL'):
            errs.append(('RECORD_TYPE', f'line {idx}: verdict={vd!r}'))
        elif is_count(o['failures']) and (vd == 'PASS') != (o['failures'] == 0):
            errs.append(('RECORD_INCONSISTENT', f'line {idx}: verdict={vd} failures={o["failures"]}'))
    return errs


# ---------------------------------------------------------------- stdout channel (V-G2)
SEPARATOR = '─' * 48
TERM_RE = re.compile(r'(?:PASS — (\d+) assertions|FAIL — (\d+) failure\(s\) across (\d+) assertions)\Z')
# any skip word on a line that is not one of the harness's own result lines (those are parsed separately)
IMPLICIT_SKIP_RE = re.compile(r'(?i)\bskip(?:s|ped|ping)?\b|略過|跳過')


def parse_stdout(raw, reasons):
    """Returns (entries, terminal) where terminal is ('PASS', 0, a) / ('FAIL', f, a) / None."""
    try:
        text = raw.decode('utf-8')
    except UnicodeDecodeError as e:
        add(reasons, 'STDOUT_UNDECODABLE', f'byte {e.start}')
        text = raw.decode('utf-8', errors='replace')
    lines = text.split('\n')
    if lines[-1] != '':
        add(reasons, 'STDOUT_TRUNCATED', f'final line without newline ({len(lines[-1])} chars)')
    lines = lines[:-1]
    term_idx = [i for i, ln in enumerate(lines) if TERM_RE.match(ln)]
    terminal = None
    if not term_idx:
        add(reasons, 'STDOUT_NO_TERMINAL', 'no PASS/FAIL summary line')
    else:
        if len(term_idx) > 1:
            add(reasons, 'STDOUT_DUPLICATE_TERMINAL', f'{len(term_idx)} summary lines at {term_idx[:5]}')
        first = term_idx[0]
        if first != len(lines) - 1:
            add(reasons, 'STDOUT_AFTER_TERMINAL', f'{len(lines) - 1 - first} line(s) after the first summary line')
        if first == 0 or lines[first - 1] != SEPARATOR:
            add(reasons, 'STDOUT_TERMINAL_FORM', 'summary line not preceded by the separator')
        m = TERM_RE.match(lines[first])
        terminal = ('PASS', 0, int(m.group(1))) if m.group(1) is not None else ('FAIL', int(m.group(2)), int(m.group(3)))
    suite, entries = None, []
    for ln in lines:
        if ln.startswith('▸ '):
            suite = ln[2:].strip()
        elif ln.startswith('  ✓ '):
            entries.append((suite, ln[4:].strip(), 'pass'))
        elif ln.startswith('  ⤼ '):
            entries.append((suite, ln[4:].split(' — skipped:', 1)[0].strip(), 'skip'))
        elif ln.startswith('  ✗ '):
            name = ln[4:].split(' — ', 1)[0].strip()
            if not entries or entries[-1] != (suite, name, 'fail'):
                entries.append((suite, name, 'fail'))
        elif IMPLICIT_SKIP_RE.search(ln):
            add(reasons, 'IMPLICIT_SKIP_MARKER', ln.strip()[:160])
    return entries, terminal


# ---------------------------------------------------------------- evidence validation (V-G1, V-G2, V-G3, §4.4)
def validate_evidence(results_raw, stdout_raw, exp, reasons, resolve=os.path.realpath):
    """Evidence check. results_raw/stdout_raw: bytes or None (missing). exp: dict with nonce, child_pid, gate_pid,
    exe_realpath, exe_sha256, exit_code (None = no exit observed), timed_out, leftover_group_processes, registered
    (list of [suite, test]), required (list), conditional (list), limits. resolve maps the self-reported executable
    path to a canonical one: the live run asks the execution host's filesystem; `revalidate` replays the recorded
    answer (None = not recorded). Returns stats."""
    lim = exp['limits']
    stats = {}
    recs = []  # (index, record) of structurally valid records
    if results_raw is None:
        add(reasons, 'RESULTS_MISSING', 'no results ledger')
    elif len(results_raw) > lim['max_results_bytes']:
        add(reasons, 'RESULTS_OVERSIZE', f'{len(results_raw)} bytes')
        results_raw = None
    if results_raw is not None:
        lines = results_raw.split(b'\n')
        if lines[-1] != b'':
            add(reasons, 'RECORD_TRUNCATED', f'final line without newline ({len(lines[-1])} bytes)')
        lines = lines[:-1]
        for idx, ln in enumerate(lines):
            if len(ln) > lim['max_record_bytes']:
                add(reasons, 'RECORD_MALFORMED', f'line {idx}: {len(ln)} bytes')
                continue
            try:
                o = strict_loads(ln)
            except GateError as e:
                add(reasons, e.code, f'line {idx}: {e.detail}')
                continue
            errs = check_record(o, idx, exp['nonce'])
            for code, detail in errs:
                add(reasons, code, detail)
            if not errs:
                recs.append((idx, o))
        if not lines:
            add(reasons, 'NO_START', 'empty ledger')
        stats['ledger_lines'] = len(lines)
    kinds = [o['kind'] for _, o in recs]
    start = end = None
    if recs:
        if kinds.count('start') > 1:
            add(reasons, 'DUPLICATE_START', f'{kinds.count("start")} start records')
        if kinds.count('end') > 1:
            add(reasons, 'DUPLICATE_TERMINAL', f'{kinds.count("end")} end records')
        if recs[0][1]['kind'] != 'start' or recs[0][0] != 0:
            add(reasons, 'NO_START' if 'start' not in kinds else 'RECORD_SEQUENCE', 'line 0 is not a valid start record')
        starts = [o for _, o in recs if o['kind'] == 'start']
        start = starts[0] if starts else None
        ends = [(i, o) for i, o in recs if o['kind'] == 'end']
        if ends:
            end_idx, end = ends[0]
            if end_idx != stats.get('ledger_lines', 0) - 1:
                add(reasons, 'RECORD_AFTER_END', f'{stats["ledger_lines"] - 1 - end_idx} line(s) after end')
    if start is not None:
        if start['pid'] != exp['child_pid']:
            add(reasons, 'PID_MISMATCH', f'start pid {start["pid"]} != observed child pid {exp["child_pid"]}')
        if start['ppid'] != exp['gate_pid']:
            add(reasons, 'PPID_MISMATCH', f'start ppid {start["ppid"]} != gate pid {exp["gate_pid"]}')
        resolved = resolve(start['exe'])
        stats['exe_report'] = {'reported': start['exe'], 'resolved': resolved}
        if resolved is None:
            add(reasons, 'EXE_RESOLUTION_UNRECORDED', f'self-reported {start["exe"][-120:]}; no resolution recorded')
        elif resolved != exp['exe_realpath']:
            add(reasons, 'EXE_PATH_MISMATCH', f'self-reported {start["exe"][-120:]} != selected {exp["exe_realpath"][-120:]}')
        if start['exe_sha256'] != exp['exe_sha256']:
            add(reasons, 'EXE_SELF_REPORT_MISMATCH', f'self-reported {start["exe_sha256"][:16]} != gate-hashed {str(exp["exe_sha256"])[:16]}')
        if start['bench_env']:
            add(reasons, 'ENV_FORBIDDEN', 'AIPET_P2_BENCH visible in the tested process')
    # sequence: start, (begin, result)*, end — strictly alternating; a trailing open begin is a crash
    results, open_b = [], None
    for i, o in recs:
        k = o['kind']
        if k == 'start':
            continue
        if k == 'begin':
            if open_b is not None:
                add(reasons, 'RECORD_SEQUENCE', f'line {i}: begin while {open_b} open')
            open_b = (o['suite'], o['test'])
        elif k == 'result':
            if open_b != (o['suite'], o['test']):
                add(reasons, 'RECORD_SEQUENCE', f'line {i}: result {o["suite"]}.{o["test"]} without its begin')
            open_b = None
            results.append(o)
        elif k == 'end':
            if open_b is not None:
                add(reasons, 'RECORD_SEQUENCE', f'line {i}: end while {open_b} open')
                open_b = None
    if open_b is not None:
        add(reasons, 'CRASHED_IN_TEST', f'{open_b[0]}.{open_b[1]}')
    if recs and end is None:
        add(reasons, 'NO_TERMINAL', f'no end record; exit={exp["exit_code"]}')
    if end is not None:
        ta = sum(r['assertions'] for r in results)
        tf = sum(r['failures'] for r in results)
        if (end['tests'], end['assertions'], end['failures']) != (len(results), ta, tf):
            add(reasons, 'RECORD_INCONSISTENT', f'end tests/assertions/failures={end["tests"]}/{end["assertions"]}/{end["failures"]} '
                                                f'!= sums {len(results)}/{ta}/{tf}')
        want_exit = 0 if end['verdict'] == 'PASS' else 1
        if exp['exit_code'] != want_exit:
            add(reasons, 'EXIT_MISMATCH', f'end verdict {end["verdict"]} but exit={exp["exit_code"]}')
    if exp.get('timed_out'):
        add(reasons, 'TIMEOUT', f'killed after {exp.get("timeout_s")}s')
    lo = exp.get('leftover_group_processes')  # V-G5: only an explicit False proves containment; absent is not False
    if lo is True:
        add(reasons, 'LEFTOVER_PROCESSES', "processes in the test binary's process group outlived it and were killed")
    elif lo is not False:
        add(reasons, 'CONTAINMENT_UNVERIFIED', f'leftover-process check returned {lo!r}')
    # stdout channel
    entries, terminal = [], None
    if stdout_raw is None:
        add(reasons, 'STDOUT_NO_TERMINAL', 'stdout not captured')
    elif len(stdout_raw) > lim['max_stdout_bytes']:
        add(reasons, 'STDOUT_OVERSIZE', f'{len(stdout_raw)} bytes')
    else:
        entries, terminal = parse_stdout(stdout_raw, reasons)
    if terminal is not None and end is not None:
        want = (end['verdict'], end['failures'] if end['verdict'] == 'FAIL' else 0, end['assertions'])
        if terminal != want:
            add(reasons, 'STDOUT_MISMATCH', f'stdout summary {terminal} != end record {want}')
    jl = [(r['suite'], r['test'], r['status']) for r in results]
    so_done, jl_done = terminal is not None, end is not None
    if so_done and jl_done:
        consistent = entries == jl
    elif jl_done:
        consistent = entries == jl[:len(entries)]
    elif so_done:
        consistent = jl == entries[:len(jl)]
    else:
        n = min(len(entries), len(jl))
        consistent = entries[:n] == jl[:n]
    if not consistent:
        first = next((i for i in range(min(len(entries), len(jl))) if entries[i] != jl[i]), min(len(entries), len(jl)))
        add(reasons, 'CHANNEL_MISMATCH', f'first divergence at #{first}: stdout={entries[first:first + 1]} '
                                         f'jsonl={jl[first:first + 1]} (len {len(entries)} vs {len(jl)})')
    # accounting
    by_key = collections.OrderedDict()
    for r in results:
        key = (r['suite'], r['test'])
        if key in by_key:
            add(reasons, 'DUPLICATE_EXECUTION', f'{key[0]}.{key[1]}')
        by_key.setdefault(key, r)
    registered = {tuple(x) for x in exp['registered']}
    for key in by_key:
        if key not in registered:
            add(reasons, 'UNEXPECTED_EXECUTION', f'{key[0]}.{key[1]}')
    counts = {'required': 0, 'required_pass': 0, 'required_fail': 0, 'required_skip': 0, 'required_vacuous': 0,
              'required_missing': 0, 'conditional': 0, 'conditional_executed': 0, 'conditional_skipped': 0}
    for key in [tuple(x) for x in exp['required']]:
        counts['required'] += 1
        r = by_key.get(key)
        name = f'{key[0]}.{key[1]}'
        if r is None:
            counts['required_missing'] += 1
            add(reasons, 'REQUIRED_NOT_EXECUTED', name)
        elif r['status'] == 'fail':
            counts['required_fail'] += 1
            add(reasons, 'REQUIRED_FAILED', f'{name} failures={r["failures"]}')
        elif r['status'] == 'skip':
            counts['required_skip'] += 1
            add(reasons, 'REQUIRED_SKIPPED', f'{name}: {r["skip_reason"][:120]}')
        elif r['assertions'] == 0:
            counts['required_vacuous'] += 1
            add(reasons, 'REQUIRED_VACUOUS', name)
        else:
            counts['required_pass'] += 1
    for key in [tuple(x) for x in exp['conditional']]:
        counts['conditional'] += 1
        r = by_key.get(key)
        name = f'{key[0]}.{key[1]}'
        if r is None:
            add(reasons, 'REQUIRED_NOT_EXECUTED', f'{name} (conditional entry point never reached)')
        elif r['status'] == 'fail':
            add(reasons, 'CONDITIONAL_FAILED', f'{name} failures={r["failures"]}')
        elif r['status'] == 'skip':
            counts['conditional_skipped'] += 1
            add(reasons, 'CONDITIONAL_SKIPPED', f'{name}: {r["skip_reason"][:120]}')
        elif r['assertions'] == 0:
            add(reasons, 'CONDITIONAL_VACUOUS', name)
        else:
            counts['conditional_executed'] += 1
            add(reasons, 'CONDITIONAL_EXECUTED', name)
    stats.update(counts)
    stats['executed_results'] = len(results)
    stats['end_record'] = end
    stats['stdout_terminal'] = list(terminal) if terminal else None
    stats['per_test'] = {f'{r["suite"]}.{r["test"]}': [r['status'], r['assertions'], r['failures']] for r in results}
    return stats


# ---------------------------------------------------------------- Swift source lexing (comments / strings)
def _skip_string(s, i):
    hashes = 0
    while s[i + hashes] == '#':
        hashes += 1
    j = i + hashes
    multi = s.startswith('"""', j)
    if multi and hashes:  # the Swift lexer's rule: a raw literal that is closed on the same line, such as #""""#, is a single-line one
        eol = s.find('\n', j)
        multi = '"' + '#' * hashes not in s[j + 2:len(s) if eol < 0 else eol]
    j += 3 if multi else 1
    close = ('"""' if multi else '"') + '#' * hashes
    esc = '\\' + '#' * hashes
    n = len(s)
    while j < n:
        if s.startswith(esc + '(', j):
            j = _skip_code_until_paren(s, j + len(esc) + 1)
            continue
        if s.startswith(esc, j):
            j += len(esc) + 1
            continue
        if s.startswith(close, j):
            return j + len(close)
        if not multi and s[j] == '\n':
            return j
        j += 1
    return n


def _skip_code_until_paren(s, j):
    depth, n = 1, len(s)
    while j < n and depth:
        if s.startswith('//', j):
            k = s.find('\n', j)
            j = n if k < 0 else k
        elif s.startswith('/*', j):
            j = _skip_block_comment(s, j)
        elif re.match(r'#*"', s[j:j + 8]):
            j = _skip_string(s, j)
        else:
            depth += {'(': 1, ')': -1}.get(s[j], 0)
            j += 1
    return j


def _skip_block_comment(s, i):
    depth, j, n = 1, i + 2, len(s)
    while j < n and depth:
        if s.startswith('/*', j):
            depth, j = depth + 1, j + 2
        elif s.startswith('*/', j):
            depth, j = depth - 1, j + 2
        else:
            j += 1
    return j


def strip_swift(src, blank_strings):
    out, i, n = [], 0, len(src)
    blank = lambda t: re.sub(r'[^\n]', ' ', t)
    while i < n:
        if src.startswith('//', i):
            k = src.find('\n', i)
            k = n if k < 0 else k
            out.append(blank(src[i:k]))
            i = k
        elif src.startswith('/*', i):
            k = _skip_block_comment(src, i)
            out.append(blank(src[i:k]))
            i = k
        elif re.match(r'#*"', src[i:i + 8]) and not (src[i] == '#' and re.match(r'#[A-Za-z]', src[i:i + 2])):
            k = _skip_string(src, i)
            out.append('"' + blank(src[i + 1:k - 1]) + '"' if blank_strings and k - i >= 2 else src[i:k])
            i = k
        else:
            out.append(src[i])
            i += 1
    return ''.join(out)


# ---------------------------------------------------------------- registrations / discovery (V-G9)
def parse_registrations(main_swift_text):
    """Returns list of {suite, test, var, method, class}. Raises GateError(REGISTRATION_UNPARSED) on anything the
    parser cannot attribute (closure registrations, non-literal suite names, unknown instance variables)."""
    code = strip_swift(main_swift_text, blank_strings=False)
    inst = {}
    for var, cls in re.findall(r'^[ \t]*let[ \t]+(\w+)[ \t]*=[ \t]*([A-Za-z_][\w.]*)\(\)[ \t]*$', code, re.M):
        if var in inst:
            raise GateError('REGISTRATION_UNPARSED', f'instance variable {var} declared twice')
        inst[var] = cls
    calls = len(re.findall(r'\brunSuite\s*\(', code))
    regs, suites = [], 0
    for m in re.finditer(r'\brunSuite\(\s*"(\w+)"\s*,\s*\[', code):
        suites += 1
        suite, j, depth = m.group(1), m.end(), 1
        while j < len(code) and depth:
            depth += {'[': 1, ']': -1}.get(code[j], 0)
            j += 1
        body = code[m.end():j - 1]
        tuples = re.findall(r'\(\s*"[^"\n]*"\s*,', body)
        parsed = re.findall(r'\(\s*"(\w+)"\s*,\s*(\w+)\.(\w+)\s*\)', body)
        if len(tuples) != len(parsed):
            raise GateError('REGISTRATION_UNPARSED', f'{suite}: {len(tuples)} tuples, {len(parsed)} method references')
        for name, var, method in parsed:
            if var not in inst:
                raise GateError('REGISTRATION_UNPARSED', f'{suite}.{name}: no `let {var} = Type()` declaration')
            regs.append({'suite': suite, 'test': name, 'var': var, 'method': method, 'class': inst[var]})
    if calls != suites:
        raise GateError('REGISTRATION_UNPARSED', f'{calls} runSuite calls, {suites} with a literal suite name and array')
    return regs


def source_test_names(test_dir):
    names = []
    for root, dirs, files in os.walk(test_dir):
        dirs.sort()
        for f in sorted(files):
            if f.endswith('.swift'):
                with open(os.path.join(root, f), encoding='utf-8') as fh:
                    code = strip_swift(fh.read(), blank_strings=True)
                names += re.findall(r'\bfunc\s+(test\w*)\s*\(\s*\)', code)
    return sorted(names)


def resolve_tools(env):
    """V-G8: tools come from the selected toolchain via xcrun; failure is classified, never a silent skip."""
    tools = {}
    for t in GATE_TOOLS:
        try:
            p = subprocess.run(['xcrun', '--find', t], capture_output=True, text=True, env=env)
        except OSError as e:
            raise GateError('TOOL_DISCOVERY_FAILED', f'xcrun unavailable: {e}')
        path = p.stdout.strip()
        if p.returncode != 0 or not path or not os.path.isfile(path):
            raise GateError('TOOL_DISCOVERY_FAILED', f'xcrun --find {t}: rc={p.returncode} {p.stderr.strip()[:200]}')
        tools[t] = path
    probe = subprocess.run([tools['swift-demangle'], '--simplified'], input='_$sSi\n', capture_output=True, text=True, env=env)
    if probe.returncode != 0 or probe.stdout.strip() != 'Int':
        raise GateError('TOOL_DISCOVERY_FAILED', f'swift-demangle probe returned {probe.stdout.strip()[:80]!r}')
    return tools


def binary_tests(binary, tools, module, env):
    prefix = f'_$s{len(module)}{module}'
    nm = subprocess.run([tools['nm'], '-U', binary], capture_output=True, text=True, env=env)
    if nm.returncode != 0:
        raise GateError('TOOL_DISCOVERY_FAILED', f'nm rc={nm.returncode}')
    syms = []
    for ln in nm.stdout.splitlines():
        parts = ln.split()
        if len(parts) >= 3 and parts[1] in ('T', 't') and parts[-1].startswith(prefix):
            syms.append(parts[-1])
    if not syms:
        raise GateError('TOOL_DISCOVERY_FAILED', f'no {module} symbols found by nm')
    dem = subprocess.run([tools['swift-demangle'], '--simplified'], input='\n'.join(syms) + '\n',
                         capture_output=True, text=True, env=env)
    lines = dem.stdout.splitlines()
    if dem.returncode != 0 or len(lines) != len(syms):
        raise GateError('TOOL_DISCOVERY_FAILED', f'swift-demangle rc={dem.returncode} lines={len(lines)} symbols={len(syms)}')
    found = set()
    for d in lines:
        m = re.fullmatch(r'([A-Za-z_][\w.]*)\.(test\w*)\(\)', d.strip())
        if m:
            found.add(f'{m.group(1)}.{m.group(2)}')
    if not found:
        raise GateError('TOOL_DISCOVERY_FAILED', 'no test methods discovered in the binary')
    return found


def check_registrations(base_regs, cand_regs, conditional, reasons):
    """Source-level inventory checks. Returns (registered, required, conditional) key lists."""
    seen = {}
    for r in cand_regs:
        k = (r['suite'], r['test'])
        if k in seen:
            add(reasons, 'DUPLICATE_REGISTRATION', f'{k[0]}.{k[1]}')
        seen[k] = r
        if r['test'] != r['method']:
            add(reasons, 'REGISTRATION_NAME_MISMATCH', f'{r["suite"]}: "{r["test"]}" -> {r["var"]}.{r["method"]}')
        if r['suite'] != r['class']:
            add(reasons, 'SUITE_CLASS_MISMATCH', f'suite {r["suite"]} runs {r["class"]}.{r["method"]}')
    for b in base_regs:
        k = (b['suite'], b['test'])
        c = seen.get(k)
        if c is None:
            add(reasons, 'REQUIRED_NOT_REGISTERED', f'{k[0]}.{k[1]} (registered in base)')
        elif (c['class'], c['method']) != (b['class'], b['method']):
            add(reasons, 'TEST_IDENTITY_CHANGED', f'{k[0]}.{k[1]}: base {b["class"]}.{b["method"]} -> {c["class"]}.{c["method"]}')
    cond = [(c['suite'], c['test']) for c in conditional]
    for k in cond:
        if k not in seen:
            raise GateError('POLICY_INVALID', f'conditional test {k[0]}.{k[1]} is not registered')
    registered = sorted(seen)
    required = [k for k in registered if k not in set(cond)]
    return registered, required, cond, seen


def check_binary_discovery(seen, btests, src_names, reasons):
    registered_methods = {f'{r["class"]}.{r["method"]}' for r in seen.values()}
    for t in sorted(registered_methods - btests):
        add(reasons, 'REGISTRATION_TARGET_UNRESOLVED', f'{t} is registered but not a discovered test symbol')
    for t in sorted(btests - registered_methods):
        add(reasons, 'UNREGISTERED_DECLARED_TEST', t)
    bin_names = sorted(t.rsplit('.', 1)[1] for t in btests)
    if src_names != bin_names:
        cs, cb = collections.Counter(src_names), collections.Counter(bin_names)
        add(reasons, 'DISCOVERY_DISAGREEMENT', f'source-only={sorted((cs - cb).elements())[:20]} '
                                               f'binary-only={sorted((cb - cs).elements())[:20]}')


# ---------------------------------------------------------------- policy
def load_policy(path):
    with open(path, 'rb') as f:
        raw = f.read()
    try:
        p = strict_loads(raw)
    except GateError as e:
        raise GateError('POLICY_INVALID', e.detail)
    need = {'schema': str, 'record_version': int, 'test_main': str, 'test_sources': str, 'test_module': str,
            'test_product': str, 'aux_products': list, 'runtime_bundles': list, 'build_inputs': list,
            'protected_paths': list, 'conditional': list, 'timeout_seconds': int, 'limits': dict}
    if not isinstance(p, dict) or set(p) != set(need):
        raise GateError('POLICY_INVALID', f'keys {sorted(p) if isinstance(p, dict) else type(p).__name__}')
    for k, t in need.items():
        if type(p[k]) is not t:
            raise GateError('POLICY_INVALID', f'{k} must be {t.__name__}')
    if p['schema'] != POLICY_SCHEMA or p['record_version'] != RECORD_VERSION:
        raise GateError('POLICY_INVALID', f'schema {p["schema"]} / record_version {p["record_version"]}')
    for c in p['conditional']:
        if not (isinstance(c, dict) and set(c) == {'suite', 'test', 'kind', 'precondition', 'rationale'}
                and all(type(v) is str and v for v in c.values())):
            raise GateError('POLICY_INVALID', f'conditional entry {c!r}')
    for k in ('build_inputs', 'protected_paths'):
        for rel in p[k]:  # a `*` is supported in the last component only; anything else would silently protect nothing
            if type(rel) is not str or not rel or os.path.normpath(rel) != rel or rel.startswith(('/', '..')) or '*' in os.path.dirname(rel):
                raise GateError('POLICY_INVALID', f'{k} entry {rel!r}')
    for b in p['runtime_bundles']:
        if not (isinstance(b, dict) and set(b) == {'bundle', 'subdir', 'source'} and all(type(v) is str for v in b.values())):
            raise GateError('POLICY_INVALID', f'runtime_bundles entry {b!r}')
    if set(p['limits']) != {'max_record_bytes', 'max_results_bytes', 'max_stdout_bytes'} or \
            not all(is_count(v) and 0 < v <= EVIDENCE_READ_CAP for v in p['limits'].values()):
        raise GateError('POLICY_INVALID', 'limits')
    return p, sha256_bytes(raw)


# ---------------------------------------------------------------- trees / identities (V-G6, V-G7, V-G10)
def dir_files(root):
    out = {}
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames.sort()
        rel_dir = os.path.relpath(dirpath, root)
        for name in list(dirnames):
            full = os.path.join(dirpath, name)
            if os.path.islink(full):
                out[os.path.normpath(os.path.join(rel_dir, name))] = 'link:' + os.readlink(full)
                dirnames.remove(name)
        for name in sorted(filenames):
            full = os.path.join(dirpath, name)
            rel = os.path.normpath(os.path.join(rel_dir, name))
            out[rel] = ('link:' + os.readlink(full)) if os.path.islink(full) else sha256_file(full)
    return out


def files_digest(files):
    return sha256_bytes(''.join(f'{p}\0{v}\n' for p, v in sorted(files.items())).encode())


def fold(path):
    """The spelling that decides whether a case- and normalization-insensitive volume finds the same name (Unicode canonical caseless match)."""
    return unicodedata.normalize('NFD', unicodedata.normalize('NFD', path).casefold())


def concerns(path, listed):
    """Whether a tree entry is at a listed path, below it, or in the place of one of its parent directories. Names are compared folded, so that another
    spelling of a listed path concerns it too. A `*` is supported in the last component only: SwiftPM prefers `Package@swift-6.swift` over Package.swift."""
    p, want = fold(path).split('/'), fold(listed).split('/')
    return all(fnmatch.fnmatchcase(a, b) if '*' in b else a == b for a, b in zip(p, want))


def input_changes(base, cand, listed):
    """The one comparison of protected and build inputs: every entry that differs between two trees and concerns a listed path, as (path, base identity,
    candidate identity). base and cand map exact paths to git's record, so a rename, even one that only changes case, is a removal and an addition."""
    return [(p, base.get(p, 'absent'), cand.get(p, 'absent')) for p in sorted(set(base) | set(cand)) if base.get(p) != cand.get(p) and any(concerns(p, x) for x in listed)]


def shown(path):
    """A path as plain ASCII, so that a look-alike spelling is visible in the reasons."""
    return path.encode('ascii', 'backslashreplace').decode()


def git_env(work):
    home = os.path.join(work, 'git-home')
    os.makedirs(home, exist_ok=True)
    return {'PATH': SAFE_PATH, 'HOME': home, 'LANG': 'C', 'GIT_CONFIG_NOSYSTEM': '1', 'GIT_TERMINAL_PROMPT': '0'}


def git(cand, env, *args):
    return subprocess.run(['git', '--no-optional-locks', '--no-replace-objects', '-c', 'core.fsmonitor=false', '-c', 'core.quotepath=off',
                           '-C', cand] + list(args), capture_output=True, env=env)


def git_status(cand, env):
    p = git(cand, env, 'status', '--porcelain=v1', '-z', '--ignored=matching', '--untracked-files=all')
    if p.returncode != 0:
        raise GateError('CANDIDATE_NOT_GIT', f'git status rc={p.returncode}')
    return sorted(e.decode('utf-8', 'replace') for e in p.stdout.split(b'\0') if e)


def candidate_identity(cand, env):
    head = git(cand, env, 'rev-parse', '--verify', 'HEAD^{commit}')
    tree = git(cand, env, 'rev-parse', '--verify', 'HEAD^{tree}')
    if head.returncode != 0 or tree.returncode != 0:
        raise GateError('CANDIDATE_NOT_GIT', 'cannot resolve HEAD')
    return head.stdout.decode().strip(), tree.stdout.decode().strip()


def tree_entries(repo, env, commit):
    """{exact path: 'mode type object-id'} of every file, symlink and submodule that git records in commit."""
    p = git(repo, env, 'ls-tree', '-r', '-z', '--full-tree', commit)
    if p.returncode != 0:  # an unreadable tree must not look like an empty one
        raise GateError('CANDIDATE_NOT_GIT', f'git ls-tree rc={p.returncode} for {commit[:12]}')
    pairs = [e.split(b'\t', 1) for e in p.stdout.split(b'\0') if e]
    entries = {path.decode('utf-8', 'surrogateescape'): record.decode() for record, path in pairs}
    if len(entries) != len(pairs):  # git tools refuse such a tree, but nothing here may depend on which of two entries counts
        raise GateError('CANDIDATE_NOT_GIT', f'{commit[:12]} records a path more than once')
    return entries


def base_identity(repo, env, commit):
    """The trusted base is a commit of the candidate's repository, given by its full id: not a branch name, not a directory."""
    if not OID_RE.match(commit):
        raise GateError('BASE_NOT_RESOLVED', f'--base must be a full commit id, not {commit[:80]!r}')
    p = git(repo, env, 'rev-parse', '--verify', f'{commit}^{{tree}}')
    if p.returncode != 0 or git(repo, env, 'cat-file', '-t', commit).stdout.strip() != b'commit':
        raise GateError('BASE_NOT_RESOLVED', f'{commit} is not a commit of the candidate repository')
    return p.stdout.decode().strip()


def recorded_file(repo, env, entries, path):
    """The bytes git records for a regular file at exactly this path; None if there is none. No checkout filter, attribute or volume is involved."""
    mode, _, oid = entries.get(path, 'absent - -').split(' ')
    if mode not in ('100644', '100755'):
        return None
    p = git(repo, env, 'cat-file', 'blob', oid)
    if p.returncode != 0:
        raise GateError('CANDIDATE_NOT_GIT', f'git cat-file rc={p.returncode} for {path}')
    return p.stdout


def recorded_registrations(repo, env, entries, path, whose):
    raw = recorded_file(repo, env, entries, path)
    try:
        if raw is not None:
            return parse_registrations(raw.decode('utf-8'))
    except UnicodeDecodeError:
        raise GateError('REGISTRATION_UNPARSED', f'{whose}: {path} is not UTF-8')
    raise GateError('REGISTRATION_UNPARSED', f'{whose}: no regular file is recorded at exactly {path}')


def bundle_identity(bin_dir, policy):
    out = {}
    for b in policy['runtime_bundles']:
        root = os.path.join(bin_dir, b['bundle'])
        out[b['bundle']] = files_digest(dir_files(root)) if os.path.isdir(root) else 'absent'
    return out


def check_bundles_match_sources(cand, bin_dir, policy, reasons):
    for b in policy['runtime_bundles']:
        src = os.path.join(cand, b['source'])
        rt = os.path.join(bin_dir, b['bundle'], b['subdir']) if b['subdir'] else os.path.join(bin_dir, b['bundle'])
        a = dir_files(src) if os.path.isdir(src) else {}
        r = dir_files(rt) if os.path.isdir(rt) else {}
        if not b['subdir']:
            r = {k: v for k, v in r.items() if k != 'Info.plist'}
        if not a or a != r:
            add(reasons, 'RESOURCE_SOURCE_MISMATCH', f'{b["bundle"]}: runtime {len(r)} files != source {len(a)} files '
                                                     f'(e.g. {sorted(set(a.items()) ^ set(r.items()))[:2]})')


# ---------------------------------------------------------------- execution
def build_env(work):
    home, tmp = os.path.join(work, 'build-home'), os.path.join(work, 'build-tmp')
    os.makedirs(home)
    os.makedirs(tmp)
    env = {'PATH': SAFE_PATH, 'HOME': home, 'TMPDIR': tmp + '/', 'LANG': 'en_US.UTF-8', 'USER': os.environ.get('USER', 'gate')}
    if os.environ.get('DEVELOPER_DIR'):
        env['DEVELOPER_DIR'] = os.environ['DEVELOPER_DIR']
    return env


def iso_env(work, results, nonce):
    home = os.path.join(work, 'home')
    for d in ('aipet-data', 'claude', 'codex', 'grok', 'xdg-data'):
        os.makedirs(os.path.join(home, d))
    tmp = os.path.join(work, 'tmp')
    os.makedirs(tmp)
    return {'PATH': SAFE_PATH, 'HOME': home, 'CFFIXED_USER_HOME': home, 'TMPDIR': tmp + '/',
            'AIPET_DATA_DIR': os.path.join(home, 'aipet-data'), 'CLAUDE_CONFIG_DIR': os.path.join(home, 'claude'),
            'CODEX_HOME': os.path.join(home, 'codex'), 'GROK_HOME': os.path.join(home, 'grok'),
            'XDG_DATA_HOME': os.path.join(home, 'xdg-data'), 'LANG': 'en_US.UTF-8', 'USER': os.environ.get('USER', 'gate'),
            'AIPET_TEST_RESULTS': results, 'AIPET_TEST_NONCE': nonce}


def builder_cmd(builder, extra):
    if builder == 'swift':
        return ['swift', 'build'] + extra
    return ['/bin/bash', 'Scripts/swiftpm.sh', 'build'] + extra


def toolchain_identity(env):
    def q(*c):
        p = subprocess.run(list(c), capture_output=True, text=True, env=env)
        return p.stdout.strip() if p.returncode == 0 else f'<rc={p.returncode}>'
    return {'swift_version': q('swift', '--version'), 'swift_path': q('xcrun', '--find', 'swift'),
            'xcode_select': q('xcode-select', '-p'), 'sdk_path': q('xcrun', '--show-sdk-path'),
            'sdk_version': q('xcrun', '--show-sdk-version'), 'arch': q('uname', '-m'),
            'os': q('sw_vers', '-productVersion'), 'developer_dir_env': env.get('DEVELOPER_DIR')}


def execute(exe, cand, env, timeout_s, stdout_path, stderr_path):
    with open(stdout_path, 'xb') as so, open(stderr_path, 'xb') as se:
        p = subprocess.Popen([exe], cwd=cand, env=env, stdin=subprocess.DEVNULL, stdout=so, stderr=se,
                             start_new_session=True)
        child_pid, timed_out = p.pid, False
        try:
            rc = p.wait(timeout=timeout_s)
        except subprocess.TimeoutExpired:
            timed_out = True
            os.killpg(p.pid, signal.SIGKILL)
            p.wait()
            rc = None
        leftover = True
        try:
            os.killpg(p.pid, signal.SIGKILL)  # contain anything the tests left running in their process group
        except ProcessLookupError:
            leftover = False
        except PermissionError:
            leftover = None
    return child_pid, rc, timed_out, leftover


# ---------------------------------------------------------------- the pipeline shared by run and nc-run
def pipeline(a, run_class, nc, m, reasons, stats):
    """Fills m (manifest), reasons and stats in place. nc is {} for formal runs and is never consulted there."""
    gate_path = os.path.realpath(__file__)
    cand = os.path.realpath(a.candidate)
    work = os.path.realpath(a.work)
    os.makedirs(work)  # must be fresh: an existing work dir is an error before anything runs
    m.update({'schema': MANIFEST_SCHEMA, 'gate_version': GATE_VERSION, 'run_class': run_class,
         'trust_mode': a.trust_mode, 'label': a.label, 'python': python_identity(),
         'started_at': now(), 'candidate': cand, 'base_commit': a.base, 'builder': a.builder,
         'gate_path': gate_path, 'gate_sha256': sha256_file(gate_path), 'gate_pid': os.getpid(),
         'build_executed': False, 'executed': False, 'nc_options': {k: v for k, v in nc.items() if v}})
    genv = git_env(work)
    # --- trusted policy / gate location (V-G10, §4.5)
    try:
        policy, m['policy_sha256'] = load_policy(a.policy)
    except GateError as e:
        add(reasons, e.code, e.detail)
        return
    m['policy_path'] = os.path.realpath(a.policy)
    # --- identities, before any candidate-controlled execution: base and candidate are two commits of one repository
    try:
        m['candidate_head'], m['candidate_tree'] = candidate_identity(cand, genv)
        m['base_tree'] = base_identity(cand, genv, a.base)
        base, head = tree_entries(cand, genv, a.base), tree_entries(cand, genv, m['candidate_head'])
        status = git_status(cand, genv)
        origin = head if a.trust_mode == 'bootstrap' else base  # the commit that the running gate and policy must come from
        gate_raw, policy_raw = recorded_file(cand, genv, origin, GATE_FILE), recorded_file(cand, genv, origin, POLICY_FILE)
    except GateError as e:
        add(reasons, e.code, e.detail)
        return
    if gate_raw is None or sha256_bytes(gate_raw) != m['gate_sha256']:
        add(reasons, *(('GATE_NOT_CANDIDATE', 'bootstrap gate must be byte-identical to the candidate gate being introduced') if a.trust_mode == 'bootstrap' else
                       ('GATE_NOT_BASE', 'running gate is not byte-identical to the trusted base gate')))
    if policy_raw is None or sha256_bytes(policy_raw) != m['policy_sha256']:
        add(reasons, 'POLICY_NOT_TRUSTED', 'bootstrap policy must be the candidate policy being introduced' if a.trust_mode == 'bootstrap' else
            'policy is not byte-identical to the trusted base policy')
    if a.trust_mode == 'bootstrap':
        held = [shown(p) for p in sorted(base) if concerns(p, VERIFICATION)]
        if held:
            add(reasons, 'BOOTSTRAP_NOT_APPLICABLE', f'base already contains verification inputs; use base-controlled: {held[:3]}')
        add(reasons, 'BOOTSTRAP_SELF_INTRODUCED_GATE', *FACT_DETAILS['BOOTSTRAP_SELF_INTRODUCED_GATE'])
    allow_build = bool(nc.get('allow_existing_build'))
    dirty = [s for s in status if not (allow_build and s == '!! .build/')]
    if dirty:
        add(reasons, 'CANDIDATE_NOT_CLEAN', f'{len(dirty)} untracked/modified/ignored entries, e.g. {dirty[:3]}')
    if os.path.lexists(os.path.join(cand, '.build')) and not allow_build:
        add(reasons, 'BUILD_NOT_CLEAN', '.build exists before the formal build')
    if a.trust_mode == 'trusted-ref' and m['candidate_head'] != a.base:
        add(reasons, 'TRUSTED_REF_MISMATCH', f'trusted-ref requires candidate HEAD == --base ({a.base!r})')
    special = [f'{r.split(" ")[0]} {shown(p)}' for p, r in sorted(head.items()) if r.startswith(('120000 ', '160000 '))]
    if special:
        add(reasons, 'TRACKED_SYMLINK', f'tracked symlinks/submodules: {special[:5]}')
    for key, code in (('build_inputs', 'BUILD_INPUT_CHANGED'),
                      ('protected_paths', 'BOOTSTRAP_PROTECTED_PATHS' if a.trust_mode == 'bootstrap' else 'PROTECTED_PATH_CHANGED')):
        for path, b, c in input_changes(base, head, policy[key]):
            add(reasons, code, f'{shown(path)}: base {b} -> candidate {c}')
    try:
        base_regs = recorded_registrations(cand, genv, base, policy['test_main'], 'base')
        cand_regs = recorded_registrations(cand, genv, head, policy['test_main'], 'candidate')
        registered, required, conditional, seen = check_registrations(base_regs, cand_regs, policy['conditional'], reasons)
    except GateError as e:
        add(reasons, e.code, e.detail)
        return
    m['inventory'] = {'base_registered': len(base_regs), 'registered': registered, 'required': required,
                      'conditional': conditional}
    benv = build_env(work)
    try:
        tools = resolve_tools(benv)
    except GateError as e:
        add(reasons, e.code, e.detail)
    if any(c in STOP_BEFORE_BUILD for c in reasons):
        m['stopped_before_build'] = sorted(c for c in reasons if c in STOP_BEFORE_BUILD)
        return
    m['tools'] = tools
    # --- build (V-G7): clean, isolated environment; the built artifact is what gets bound and executed
    m['toolchain'] = toolchain_identity(benv)
    m['build_executed'] = True
    try:
        b = subprocess.run(builder_cmd(a.builder, []), cwd=cand, env=benv, capture_output=True,
                           timeout=policy['timeout_seconds'])
        b_out, b_err, b_rc = b.stdout, b.stderr, b.returncode
    except subprocess.TimeoutExpired as e:
        b_out, b_err, b_rc = e.stdout or b'', e.stderr or b'', None
    with open(os.path.join(a.out, 'build.log'), 'xb') as f:
        f.write(b_out[-200000:] + b'\n--- stderr ---\n' + b_err[-200000:])
    m['build_exit'] = b_rc
    m['build_log_sha256'] = sha256_file(os.path.join(a.out, 'build.log'))
    if b_rc != 0:
        add(reasons, 'BUILD_FAILED', 'build timed out' if b_rc is None else f'exit {b_rc}')
        return
    bp = subprocess.run(builder_cmd(a.builder, ['--show-bin-path']), cwd=cand, env=benv, capture_output=True, text=True)
    bin_dir = os.path.realpath(bp.stdout.strip().splitlines()[-1]) if bp.returncode == 0 and bp.stdout.strip() else ''
    m['bin_dir'] = bin_dir
    if not bin_dir.startswith(os.path.join(cand, '.build') + os.sep):
        add(reasons, 'BUILD_OUTPUT_UNEXPECTED', f'bin path {bin_dir!r} is not inside the candidate .build')
        return
    post_build = [s for s in git_status(cand, genv) if s != '!! .build/']
    if post_build:
        add(reasons, 'BUILD_MUTATED_CANDIDATE', f'{post_build[:3]}')
    exe = os.path.join(bin_dir, policy['test_product'])
    products = [policy['test_product']] + policy['aux_products']
    for prod in products:
        pth = os.path.join(bin_dir, prod)
        if not os.path.isfile(pth) or os.path.islink(pth):
            add(reasons, 'BUILD_OUTPUT_UNEXPECTED', f'{prod} missing or not a regular file')
            return
    # tests reach aux products through the cwd-relative .build/debug path; it must resolve to the bound artifact
    for prod in policy['aux_products']:
        rel = os.path.realpath(os.path.join(cand, '.build', 'debug', prod))
        if rel != os.path.realpath(os.path.join(bin_dir, prod)):
            add(reasons, 'RUNTIME_RESOURCE_PATH', f'.build/debug/{prod} -> {rel}')
    m['binaries_pre'] = {prod: sha256_file(os.path.join(bin_dir, prod)) for prod in products}
    check_bundles_match_sources(cand, bin_dir, policy, reasons)
    m['bundles_pre'] = bundle_identity(bin_dir, policy)
    try:
        btests = binary_tests(exe, tools, policy['test_module'], benv)
        src_names = source_test_names(os.path.join(cand, policy['test_sources']))
        check_binary_discovery(seen, btests, src_names, reasons)
        m['discovery'] = {'binary_tests': len(btests), 'source_test_decls': len(src_names)}
    except GateError as e:
        add(reasons, e.code, e.detail)
        return
    if any(c in STOP_BEFORE_EXECUTION for c in reasons):
        m['stopped_before_execution'] = sorted(c for c in reasons if c in STOP_BEFORE_EXECUTION)
        return
    # --- execution (V-G3): gate-selected executable, observed child pid, fresh nonce
    nonce = secrets.token_hex(16)
    results = os.path.join(a.out, 'results.jsonl')
    if nc.get('preexisting_results'):
        with open(nc['preexisting_results'], 'rb') as src, open(results, 'xb') as dst:
            dst.write(src.read())
    if os.path.lexists(results):
        add(reasons, 'RESULTS_PREEXISTING', 'results ledger exists before execution')
        return
    env = iso_env(os.path.join(work, 'iso'), results, nc.get('override_nonce') or nonce)
    for kv in nc.get('inject_env') or []:
        k, v = kv.split('=', 1)
        env[k] = v
    run_exe = os.path.realpath(nc['substitute_binary']) if nc.get('substitute_binary') else exe
    timeout_s = nc.get('timeout') or policy['timeout_seconds']
    m.update({'nonce': nonce, 'executable': exe, 'env_keys': sorted(env), 'cwd': cand, 'timeout_s': timeout_s})
    child_pid, rc, timed_out, leftover = execute(run_exe, cand, env, timeout_s, os.path.join(a.out, 'stdout.txt'),
                                                 os.path.join(a.out, 'stderr.txt'))
    m.update({'executed': True, 'child_pid': child_pid, 'exit_code': rc, 'timed_out': timed_out,
              'leftover_group_processes': leftover, 'finished_at': now()})
    if nc.get('mutate_resource_after_exit'):
        with open(os.path.join(bin_dir, nc['mutate_resource_after_exit']), 'ab') as f:
            f.write(b'\n')
    # --- post-execution identity (V-G6, V-G3)
    m['binaries_post'] = {prod: sha256_file(os.path.join(bin_dir, prod)) for prod in products}
    m['bundles_post'] = bundle_identity(bin_dir, policy)
    m['candidate_unchanged'] = candidate_identity(cand, genv) == (m['candidate_head'], m['candidate_tree']) and \
        not [s for s in git_status(cand, genv) if s != '!! .build/']
    if not m['candidate_unchanged']:
        add(reasons, 'CANDIDATE_MUTATED', *FACT_DETAILS['CANDIDATE_MUTATED'])
    exp = {'nonce': nonce, 'child_pid': child_pid, 'gate_pid': os.getpid(), 'exe_realpath': os.path.realpath(exe),
           'exe_sha256': m['binaries_pre'][policy['test_product']], 'exit_code': rc, 'timed_out': timed_out,
           'timeout_s': timeout_s, 'registered': registered, 'required': required, 'conditional': conditional,
           'limits': policy['limits'], 'leftover_group_processes': leftover}
    m['expectations'] = {k: v for k, v in exp.items() if k not in ('registered', 'required', 'conditional')}
    # each evidence file is read once: the bytes that are validated are the bytes whose hashes are recorded
    ev_raw = {n: read_evidence(os.path.join(a.out, n)) for n in MANDATORY_EVIDENCE}
    m['evidence'] = {n: None if b is None else sha256_bytes(b) for n, b in ev_raw.items()}
    # derived holds exactly the reasons that follow from the recorded evidence and manifest; `revalidate` re-derives them
    derived = {}
    check_drift(m, derived)
    check_presence(m, derived)
    stats.update(validate_evidence(ev_raw['results.jsonl'], ev_raw['stdout.txt'], exp, derived))
    m.update({'exe_report': stats.get('exe_report'), 'rederivable_reasons': sorted(derived)})
    for code, details in derived.items():
        reasons.setdefault(code, []).extend(details)


def check_drift(m, reasons):
    """V-G6, V-G3: recorded pre/post identities of the bound binaries and resource bundles must be equal."""
    if m['binaries_post'] != m['binaries_pre']:
        add(reasons, 'BINARY_CHANGED_DURING_RUN', 'a bound binary changed during execution')
    pre, post = m['bundles_pre'], m['bundles_post']
    if post != pre:
        add(reasons, 'RESOURCE_DRIFT', f'{sorted(k for k in set(pre) | set(post) if pre.get(k) != post.get(k))}')


def check_presence(m, reasons):
    """A mandatory evidence file that was missing or unreadable after the run rejects it, whatever the test counters say."""
    for n in MANDATORY_EVIDENCE:
        if m['evidence'].get(n) is None:
            add(reasons, 'EVIDENCE_MISSING', f'{n}: missing or unreadable after the run')


def python_identity():
    return {'version': platform.python_version(), 'implementation': platform.python_implementation(),
            'executable': os.path.realpath(sys.executable)}


def read_or_none(p):
    """At most EVIDENCE_READ_CAP + 1 bytes: a longer file is recorded and hashed by that prefix, read the same way by `run`
    and `revalidate`."""
    if not os.path.isfile(p):
        return None
    with open(p, 'rb') as f:
        return f.read(EVIDENCE_READ_CAP + 1)


def read_evidence(p):
    """`run` only: evidence that exists but cannot be read is as good as missing. It is a rejection, not a gate error."""
    try:
        return read_or_none(p)
    except OSError:
        return None


def json_bytes(obj):
    return (json.dumps(obj, indent=1, sort_keys=True, ensure_ascii=False) + '\n').encode('utf-8')


def write_json_x(path, obj):
    with open(path, 'xb') as f:
        f.write(json_bytes(obj))


def bound_manifest(m, reasons):
    """`revalidate` reads at most EVIDENCE_READ_CAP + 1 bytes of run-manifest.json, so a longer one could never be checked: the run
    fails closed instead. The projection uses the longest verdict and scope strings, so any manifest that can still pass is no
    longer than it; a longer file is still written, as an INVALID record."""
    projected = dict(m, execution_verdict='INCOMPLETE', candidate_scope='REJECTED_BEFORE_EXECUTION', reasons=render(reasons))
    projected.setdefault('evidence', {})
    size = len(json_bytes(projected))
    if size > EVIDENCE_READ_CAP:
        add(reasons, 'GATE_INTERNAL_ERROR', f'run-manifest.json would be {size} bytes, over the {EVIDENCE_READ_CAP}-byte read cap')


def candidate_scope(m, reasons):
    """May the job go on to run other candidate-controlled scripts? Only ACCEPTED permits it: every scope check passed, the test
    binary was executed, the candidate tree was unchanged afterwards, and the gate got through its own checks. The others fail closed."""
    if m.get('build_executed') is not True:
        rejected = any(c in STOP_BEFORE_BUILD and c not in INFRASTRUCTURE for c in reasons)
        return 'REJECTED_BEFORE_BUILD' if rejected else 'UNDETERMINED'
    if m.get('executed') is not True:
        rejected = any(c in STOP_BEFORE_EXECUTION or c == 'BUILD_OUTPUT_UNEXPECTED' for c in reasons)
        return 'REJECTED_BEFORE_EXECUTION' if rejected else 'UNDETERMINED'
    if m.get('candidate_unchanged') is False:
        return 'REJECTED_AFTER_EXECUTION'
    return 'ACCEPTED' if m.get('candidate_unchanged') is True and not INFRASTRUCTURE & set(reasons) else 'UNDETERMINED'


SHARED_KEYS = ('gate_version', 'run_class', 'trust_mode', 'label', 'candidate_scope', 'execution_verdict', 'reasons',
               'evidence')
IDENTITY_KEYS = ('candidate_head', 'candidate_tree', 'base_commit', 'policy_sha256', 'gate_sha256', 'python',
                 'binaries_pre', 'binaries_post', 'bundles_pre', 'bundles_post', 'build_executed', 'executed',
                 'candidate_unchanged', 'child_pid', 'exit_code', 'timed_out', 'leftover_group_processes', 'nonce',
                 'exe_report', 'nc_options')
COUNT_KEYS = ('required', 'required_pass', 'required_fail', 'required_skip', 'required_vacuous', 'required_missing',
              'conditional', 'conditional_executed', 'conditional_skipped', 'executed_results')


def recorded_stats(stats):
    return {'counts': {k: stats.get(k) for k in COUNT_KEYS}, 'end_record': stats.get('end_record'),
            'stdout_terminal': stats.get('stdout_terminal')}


def render(reasons):
    return {k: {'state': REASON_STATE.get(k, 'INVALID'), 'details': d} for k, d in sorted(reasons.items())}


def finish(out, m, reasons, stats, extra):
    for c in unknown_codes(reasons):
        add(reasons, 'UNKNOWN_REASON_CODE', c)
    ev = verdict_of(reasons)
    m.update({'execution_verdict': ev, 'candidate_scope': candidate_scope(m, reasons), 'reasons': render(reasons)})
    m.setdefault('evidence', {})
    write_json_x(os.path.join(out, 'run-manifest.json'), m)
    if 'per_test' in stats:
        write_json_x(os.path.join(out, 'per-test.json'), stats['per_test'])
    gate = dict(extra, schema=GATE_SCHEMA, written_at=now(), identity={k: m.get(k) for k in IDENTITY_KEYS},
                manifest_sha256=sha256_file(os.path.join(out, 'run-manifest.json')), **recorded_stats(stats))
    gate.update({k: m.get(k) for k in SHARED_KEYS})
    write_json_x(os.path.join(out, 'GATE.json'), gate)
    nonpass = {k: len(d) for k, d in sorted(reasons.items()) if REASON_STATE.get(k, 'INVALID') != 'INFO'}
    print(f'AIPET_GATE run_class={gate["run_class"]} trust_mode={gate["trust_mode"]} execution={ev} '
          f'acceptance={gate.get("acceptance_verdict")} candidate_scope={gate["candidate_scope"]} '
          f'nc_result={gate.get("nc_result")} reasons={nonpass} counts={gate["counts"]}')
    return gate


def acceptance_for(trust_mode, execution_verdict):
    if execution_verdict != 'PASS':
        return execution_verdict
    return {'base-controlled': 'PASS', 'trusted-ref': 'PASS', 'bootstrap': 'OWNER_ACCEPTANCE_REQUIRED'}.get(trust_mode, 'INVALID')


def exit_status(acceptance_verdict):
    """`run` only. 0 for accepted evidence; 3 when execution passed but acceptance is the owner's decision (§4.5)."""
    return {'PASS': EXIT_ACCEPTED, 'OWNER_ACCEPTANCE_REQUIRED': EXIT_OWNER_DECISION}.get(acceptance_verdict, EXIT_NOT_ACCEPTED)


def cmd_run(a):
    os.makedirs(a.out)
    m, reasons, stats = {'run_class': 'formal', 'trust_mode': a.trust_mode, 'label': a.label}, {}, {}
    try:
        pipeline(a, 'formal', {}, m, reasons, stats)
    except Exception:
        add(reasons, 'GATE_INTERNAL_ERROR', traceback.format_exc()[-2000:])
    bound_manifest(m, reasons)
    ev = verdict_of(reasons) if not unknown_codes(reasons) else 'INVALID'
    gate = finish(a.out, m, reasons, stats, {'acceptance_verdict': acceptance_for(a.trust_mode, ev)})
    return exit_status(gate['acceptance_verdict']) if gate['execution_verdict'] == 'PASS' else EXIT_NOT_ACCEPTED


def nc_result_of(reasons, expect, expect_failed_test):
    """V-G11: a negative control counts only if the run is non-PASS AND every pre-registered mechanism fired."""
    ev = verdict_of(reasons)
    missing = [c for c in expect if c not in reasons]
    missing += [f'REQUIRED_FAILED:{t}' for t in expect_failed_test
                if not any(d.split(' ', 1)[0] == t for d in reasons.get('REQUIRED_FAILED', []))]
    if not expect:
        return 'MECHANISM_NOT_DEMONSTRATED', ['<no expected mechanism declared>']
    if ev == 'PASS':
        return 'NOT_REJECTED', missing
    if missing or 'GATE_INTERNAL_ERROR' in reasons:
        return 'MECHANISM_NOT_DEMONSTRATED', missing
    return 'REJECTED_AS_EXPECTED', missing


def cmd_nc_run(a):
    os.makedirs(a.out)
    nc = {'allow_existing_build': a.nc_allow_existing_build, 'substitute_binary': a.nc_substitute_binary,
          'override_nonce': a.nc_override_nonce, 'inject_env': a.nc_inject_env,
          'preexisting_results': a.nc_preexisting_results, 'mutate_resource_after_exit': a.nc_mutate_resource_after_exit,
          'timeout': a.nc_timeout}
    m, reasons, stats = {'run_class': 'negative-control', 'trust_mode': a.trust_mode, 'label': a.label}, {}, {}
    try:
        pipeline(a, 'negative-control', nc, m, reasons, stats)
    except Exception:
        add(reasons, 'GATE_INTERNAL_ERROR', traceback.format_exc()[-2000:])
    bound_manifest(m, reasons)
    nc_result, missing = nc_result_of(reasons, a.expect, a.expect_failed_test)
    finish(a.out, m, reasons, stats, {'acceptance_verdict': 'NOT_ACCEPTANCE', 'nc_result': nc_result,
                                      'nc_expected': a.expect, 'nc_expected_failed_tests': a.expect_failed_test,
                                      'nc_missing_expected': missing})
    return EXIT_NC_REJECTED if nc_result == 'REJECTED_AS_EXPECTED' else EXIT_NOT_ACCEPTED


# ---------------------------------------------------------------- diagnostic inspection of a recorded run (V-G5)
GATE_KEYS = frozenset(SHARED_KEYS) | {'schema', 'acceptance_verdict', 'written_at', 'identity', 'manifest_sha256', 'counts',
                                      'end_record', 'stdout_terminal'}
NC_GATE_KEYS = {'nc_result', 'nc_expected', 'nc_expected_failed_tests', 'nc_missing_expected'}
MANIFEST_KEYS = frozenset(SHARED_KEYS) | frozenset(IDENTITY_KEYS) | frozenset(
    '''schema started_at finished_at candidate base_tree builder gate_path gate_pid policy_path inventory tools toolchain
    build_exit build_log_sha256 bin_dir discovery executable env_keys cwd timeout_s expectations rederivable_reasons'''.split())
EXPECTATION_KEYS = {'nonce', 'child_pid', 'gate_pid', 'exe_realpath', 'exe_sha256', 'exit_code', 'timed_out', 'timeout_s',
                    'limits', 'leftover_group_processes'}
INVENTORY_KEYS = {'base_registered', 'registered', 'required', 'conditional'}
STEPS = collections.OrderedDict((  # what one inspection can check; only the steps that ran for the record are reported as checked
    ('schema', 'one supported schema and gate version in both records'),
    ('pair', 'GATE.json against run-manifest.json: identities, reasons, verdicts, candidate scope, evidence hashes (V-G3, V-G5)'),
    ('keys', 'exact key sets of both records of an executed run'),
    ('facts', 'the recorded facts against each other: how far the run got, build result, timeout, unchanged tree, trust mode'),
    ('bytes', 'evidence bytes against both recorded hash inventories; all mandatory files present (V-G5)'),
    ('drift', 'binary drift and resource drift, re-derived from the recorded identities (V-G6)'),
    ('ledger', 'ledger and stdout validity, cross-channel agreement, accounting, start-record identity, timeout and containment, '
               'against the recorded expectations (V-G1, V-G2, V-G3, V-G5, §4.4)'),
    ('reasons', 'recorded reasons against the re-derived ones, in both directions and with their details; counts and terminal records')))
NOT_CHECKED = (
    'who wrote these files: every hash comes from this directory (no trust anchor)',
    'that the recorded facts were really observed: pid, exit status, timeout, containment, build result, unchanged tree, binary and bundle '
    'hashes. A contradiction between them is found; a consistent invention is not',
    'that the identities are the right ones: candidate_head, candidate_tree, base_commit, base_tree, gate_sha256, policy_sha256, label. The two records '
    'are only compared with each other',
    'pre-build scope, clean build, build inputs, test discovery, which tests are required or conditional (V-G7, V-G9, V-G10), and which '
    'protected paths a bootstrap changes, even that the list is missing: recorded claims only',
    'builder, env_keys, tools, toolchain, python, limits, timeout_s, paths, times, inventory.base_registered: recorded claims only',
    'build.log and per-test.json')


def canon(x):
    return json.dumps(x, sort_keys=True, ensure_ascii=False)  # unlike ==, keeps 0, false and 0.0 apart


def typed_identities(m):
    """The recorded binary and bundle identities, or a classified rejection ('absent' is a legal bundle identity)."""
    for k in ('binaries_pre', 'binaries_post', 'bundles_pre', 'bundles_post'):
        v = m.get(k)
        if not (isinstance(v, dict) and v and all(type(x) is str and (SHA256_RE.match(x) or (x == 'absent' and k.startswith('bundles')))
                                                  for x in v.values())):
            raise GateError('ORIGINAL_EVIDENCE_INVALID', f'manifest {k} is not a map of sha256 values')
    for k, form in (('candidate_head', OID_RE), ('candidate_tree', OID_RE), ('policy_sha256', SHA256_RE), ('gate_sha256', SHA256_RE)):
        if type(m.get(k)) is not str or not form.match(m[k]):
            raise GateError('ORIGINAL_EVIDENCE_INVALID', f'manifest {k}={m.get(k)!r} is not an object id or hash')
    return m


def typed_expectations(m):
    """The manifest's expectations and inventory in the shape validate_evidence needs, or a classified rejection."""
    e, inv = m.get('expectations'), m.get('inventory')
    want = {'nonce': lambda v: type(v) is str and NONCE_RE.match(v), 'child_pid': lambda v: is_count(v) and v > 0,
            'gate_pid': lambda v: is_count(v) and v > 0, 'exe_realpath': lambda v: type(v) is str and v,
            'exe_sha256': lambda v: type(v) is str and SHA256_RE.match(v), 'exit_code': lambda v: v is None or is_int(v),
            'timed_out': lambda v: type(v) is bool, 'timeout_s': lambda v: is_count(v) and v > 0,
            'limits': lambda v: isinstance(v, dict) and set(v) == {'max_record_bytes', 'max_results_bytes', 'max_stdout_bytes'}
            and all(is_count(x) and x > 0 for x in v.values())}
    if not isinstance(e, dict) or not isinstance(inv, dict):
        raise GateError('ORIGINAL_EVIDENCE_INVALID', 'the manifest records no execution expectations/inventory')
    bad = sorted(k for k, ok in want.items() if k not in e or not ok(e[k]))
    lists = {k: inv.get(k) for k in ('registered', 'required', 'conditional')}
    pairs = {k: {tuple(x) for x in v if isinstance(x, list) and len(x) == 2 and all(type(s) is str and IDENT.match(s) for s in x)}
             for k, v in lists.items() if isinstance(v, list)}
    bad += sorted(f'inventory.{k}' for k, v in lists.items() if k not in pairs or len(pairs[k]) != len(v))
    if not bad and (pairs['required'] & pairs['conditional'] or pairs['required'] | pairs['conditional'] != pairs['registered']):
        bad = ['inventory: required and conditional must partition registered']
    if bad:
        raise GateError('ORIGINAL_EVIDENCE_INVALID', f'unusable manifest fields {bad[:12]}')
    return dict(e, **lists)


def check_reason_record(name, doc, findings):
    rs = doc.get('reasons')
    if not isinstance(rs, dict):
        add(findings, 'REASON_RECORD_INVALID', f'{name}: reasons is {type(rs).__name__}')
        return
    for code in unknown_codes(rs):
        add(findings, 'UNKNOWN_REASON_CODE', f'{name}: {code}')
    for code, r in sorted(rs.items()):
        if not (isinstance(r, dict) and set(r) == {'state', 'details'} and r['state'] == REASON_STATE.get(code, 'INVALID')
                and isinstance(r['details'], list) and r['details'] and all(type(d) is str for d in r['details'])):
            add(findings, 'REASON_RECORD_INVALID', f'{name}: {code}')
    if doc.get('execution_verdict') != verdict_of(rs):
        add(findings, 'VERDICT_RECORD_INCONSISTENT', f'{name}: execution_verdict={doc.get("execution_verdict")!r}, '
                                                     f'its reasons imply {verdict_of(rs)}')


def check_facts(om, recorded, findings):
    """The recorded facts against each other and against the reasons they allow. `run` acts on each of these facts, so a
    combination it cannot produce is a contradiction. Returns the reason codes that the facts alone demand."""
    def wrong(text):
        add(findings, 'RECORDED_FACTS_CONTRADICT', text)

    bootstrap, codes = om.get('trust_mode') == 'bootstrap', set(recorded) - set(unknown_codes(recorded))
    if om.get('executed') is not True:
        built = om.get('build_executed') is True
        stops, where = (BUILD_STAGE, 'after the build started') if built else (STOP_BEFORE_BUILD, 'before the build')
        if not codes & (stops | {'GATE_INTERNAL_ERROR'}):
            wrong(f'the test binary was not executed, but no recorded reason ends a run {where}')
        other = codes - stops - {'GATE_INTERNAL_ERROR'} - ({'BOOTSTRAP_SELF_INTRODUCED_GATE', 'BOOTSTRAP_PROTECTED_PATHS'} if bootstrap else set())
        if other:
            wrong(f'{sorted(other)} cannot come from a run that ended {where}')
        return set()
    n = len(om['inventory']['registered']) if isinstance(om.get('inventory'), dict) and isinstance(om['inventory'].get('registered'), list) else None
    build_dir, exe = f'{om.get("candidate")}/.build/', str(om.get('executable'))
    for ok, text in (
            (om.get('build_executed') is True, f'build_executed={om.get("build_executed")!r}'),
            (is_int(om.get('build_exit')) and om['build_exit'] == 0, f'build_exit={om.get("build_exit")!r}'),
            (str(om.get('bin_dir')).startswith(build_dir) and os.path.dirname(exe) == om.get('bin_dir'), f'bin_dir={om.get("bin_dir")!r} and '
             f'executable={om.get("executable")!r} are not in the candidate build directory'),
            (canon(om.get('discovery')) == canon({'binary_tests': n, 'source_test_decls': n}), f'discovery={om.get("discovery")!r} with {n} registered tests'),
            (om.get('trust_mode') != 'trusted-ref' or om.get('candidate_head') == om.get('base_commit'), 'trusted-ref names another commit than candidate_head'),
            (type(om.get('candidate_unchanged')) is bool, f'candidate_unchanged={om.get("candidate_unchanged")!r}'),
            ((om.get('exit_code') is None) == (om.get('timed_out') is True), f'exit_code={om.get("exit_code")!r} with timed_out={om.get("timed_out")!r}')):
        if not ok:
            wrong(f'the test binary was executed, but {text}')
    return ({'CANDIDATE_MUTATED'} if om.get('candidate_unchanged') is False else set()) | ({'BOOTSTRAP_SELF_INTRODUCED_GATE'} if bootstrap else set())


def nc_record_follows(og):
    """Whether a negative control's nc_result follows from its recorded reasons and declared expectations."""
    lists, rs = (og.get('nc_expected'), og.get('nc_expected_failed_tests')), og.get('reasons')
    details = [r.get('details') if isinstance(r, dict) else None for r in rs.values()] if isinstance(rs, dict) else [None]
    if not all(isinstance(v, list) and all(type(x) is str for x in v) for v in list(lists) + details):
        return False
    return [og.get('nc_result'), og.get('nc_missing_expected')] == list(nc_result_of(dict(zip(rs, details)), *lists))


def check_record_pair(og, om, findings):
    """GATE.json against run-manifest.json, and each against itself."""
    executed = om.get('executed') is True
    nc, mode = om.get('run_class') == 'negative-control', om.get('trust_mode')
    if om.get('run_class') not in ('formal', 'negative-control') or mode not in TRUST_MODES or (not nc and om.get('nc_options') != {}):
        add(findings, 'ORIGINAL_EVIDENCE_INVALID', f'run_class={om.get("run_class")!r} trust_mode={mode!r} nc_options={om.get("nc_options")!r}')
    ident, e, inv = ({} if not isinstance(d, dict) else d for d in (og.get('identity'), om.get('expectations'), om.get('inventory')))
    for name, doc, keys in (('GATE.json', og, GATE_KEYS | NC_GATE_KEYS if nc else GATE_KEYS), ('run-manifest.json', om, MANIFEST_KEYS),
                            ('GATE.json identity', ident, set(IDENTITY_KEYS)), ('manifest expectations', e, EXPECTATION_KEYS),
                            ('manifest inventory', inv, INVENTORY_KEYS)):
        if executed and set(doc) != keys:
            add(findings, 'ORIGINAL_EVIDENCE_INVALID', f'{name}: missing keys {sorted(keys - set(doc))[:8]}, '
                                                       f'unexpected keys {sorted(set(doc) - keys)[:8]}')
    for name, doc in (('GATE.json', og), ('run-manifest.json', om)):
        check_reason_record(name, doc, findings)
    want = 'NOT_ACCEPTANCE' if nc else acceptance_for(mode, og.get('execution_verdict')) if mode in TRUST_MODES else 'INVALID'
    if og.get('acceptance_verdict') != want:
        add(findings, 'VERDICT_RECORD_INCONSISTENT', f'GATE.json: acceptance_verdict={og.get("acceptance_verdict")!r}, expected {want!r}')
    if nc and not nc_record_follows(og):
        add(findings, 'VERDICT_RECORD_INCONSISTENT', f'GATE.json: nc_result={og.get("nc_result")!r} does not follow from its reasons and expectations')
    pairs = [(k, og.get(k), om.get(k)) for k in SHARED_KEYS] + [(f'identity.{k}', ident.get(k), om.get(k)) for k in IDENTITY_KEYS]
    if executed:
        bins = om.get('binaries_pre') if isinstance(om.get('binaries_pre'), dict) else {}
        pairs += [(f'manifest expectations.{k}', e.get(k), om.get(k)) for k in
                  ('nonce', 'child_pid', 'gate_pid', 'exit_code', 'timed_out', 'timeout_s', 'leftover_group_processes')]
        pairs += [('manifest expectations.exe_realpath', e.get('exe_realpath'), om.get('executable')),
                  ('manifest expectations.exe_sha256', e.get('exe_sha256'), bins.get(os.path.basename(str(om.get('executable')))))]
    for k, x, y in pairs:
        if canon(x) != canon(y):
            add(findings, 'ORIGINAL_RECORDS_DISAGREE', k)
    if om.get('candidate_scope') != candidate_scope(om, om['reasons'] if isinstance(om.get('reasons'), dict) else {}):
        add(findings, 'ORIGINAL_RECORDS_DISAGREE', 'candidate_scope does not follow from the recorded facts')


def inspect_run(raw, substituted, findings, trace):
    """raw: {file name: bytes or None}, each read once. Returns (GATE.json, manifest, re-derived reasons, stats). trace collects
    the steps that ran and the reasons that the recorded facts alone demand."""
    docs = {}
    for name in ('GATE.json', 'run-manifest.json'):
        try:
            if raw[name] is None:
                raise GateError('ORIGINAL_EVIDENCE_INVALID', 'missing')
            docs[name] = strict_loads(raw[name])
            if not isinstance(docs[name], dict):
                raise GateError('ORIGINAL_EVIDENCE_INVALID', 'not a JSON object')
        except GateError as e:
            add(findings, 'ORIGINAL_EVIDENCE_INVALID', f'{name}: {e}')
            docs[name] = {}
    og, om = docs['GATE.json'], docs['run-manifest.json']
    if not og or not om:
        return og, om, {}, {}
    supported, executed = True, om.get('executed') is True
    recorded = om['reasons'] if isinstance(om.get('reasons'), dict) else {}
    trace['ran'].append('schema')
    for name, doc, want in (('GATE.json', og, GATE_SCHEMA), ('run-manifest.json', om, MANIFEST_SCHEMA)):
        got = doc.get('schema')
        if 'schema' in doc and type(got) is not str:
            add(findings, 'RECORD_SCHEMA_MALFORMED', f'{name}: schema={got!r}')
        elif got != want or doc.get('gate_version') != GATE_VERSION:
            add(findings, 'RECORD_SCHEMA_UNSUPPORTED', f'{name}: schema={got!r} gate_version={doc.get("gate_version")!r}; '
                                                       f'this gate inspects {want} from {GATE_VERSION}')
        supported = supported and got == want and doc.get('gate_version') == GATE_VERSION
    if og.get('manifest_sha256') != sha256_bytes(raw['run-manifest.json']):
        add(findings, 'EVIDENCE_HASH_MISMATCH', 'run-manifest.json differs from the hash recorded in GATE.json')
    if supported:
        check_record_pair(og, om, findings)
        trace['facts'] = check_facts(om, recorded, findings)
        trace['ran'] += ['pair', 'keys', 'facts'] if executed else ['pair', 'facts']
    if not executed:
        add(findings, 'NO_EXECUTION_EVIDENCE', f'the manifest records executed={om.get("executed")!r}; nothing to inspect')
        return og, om, {}, {}
    if type(om.get('leftover_group_processes')) is not bool:
        legacy = om.get('leftover_session_processes', '<absent>')
        add(findings, 'CONTAINMENT_UNVERIFIED', f'manifest leftover_group_processes={om.get("leftover_group_processes", "<absent>")!r}; '
                                                f'legacy leftover_session_processes={legacy!r} is not a substitute')
    for name, doc in (('GATE.json', og), ('run-manifest.json', om)):
        ev = doc.get('evidence')
        if supported and not (isinstance(ev, dict) and set(ev) == set(MANDATORY_EVIDENCE)
                              and all(v is None or (type(v) is str and SHA256_RE.match(v)) for v in ev.values())):
            add(findings, 'EVIDENCE_INVENTORY_INVALID', f'{name}: evidence={canon(ev)[:200]}')
        for n in MANDATORY_EVIDENCE:
            if n not in substituted and isinstance(ev, dict) and (n in ev or supported) \
                    and ev.get(n) != (None if raw[n] is None else sha256_bytes(raw[n])):
                add(findings, 'EVIDENCE_HASH_MISMATCH', f'{n} differs from the hash recorded in {name}')
    for n in MANDATORY_EVIDENCE:
        if raw[n] is None:
            add(findings, 'EVIDENCE_MISSING', n)
    trace['ran'].append('bytes')
    derived, stats, rep = {}, {}, om.get('exe_report')

    def replay(reported):  # compare strings only: this host's filesystem can neither hide nor invent a difference
        if not (isinstance(rep, dict) and set(rep) == {'reported', 'resolved'}):
            return None
        return rep['resolved'] if rep['reported'] == reported else reported

    try:
        exp = typed_expectations(om)
        if supported:
            check_drift(typed_identities(om), derived)
            if isinstance(om.get('evidence'), dict) and set(om['evidence']) == set(MANDATORY_EVIDENCE):  # anything else is already reported
                check_presence(om, derived)
            trace['ran'].append('drift')
        stats = validate_evidence(raw['results.jsonl'], raw['stdout.txt'], exp, derived, replay)
        trace['ran'].append('ledger')
    except GateError as e:
        add(findings, e.code, e.detail)
    if supported and stats:
        # Both directions: the recorded reasons are exactly those that the evidence and the recorded facts yield. The only
        # exceptions are the claims nothing here can confirm, and unknown codes, which are already reported by name.
        trace['ran'].append('reasons')
        due, claims = set(derived) | trace['facts'], CLAIM_REASONS if om.get('trust_mode') == 'bootstrap' else {'GATE_INTERNAL_ERROR'}
        missing, extra = due - set(recorded), set(recorded) - due - claims - set(unknown_codes(recorded))
        if canon(sorted(derived)) != canon(om.get('rederivable_reasons')) or missing or extra:
            add(findings, 'REASONS_NOT_REPRODUCED', f're-derived {sorted(derived)}, recorded as re-derivable '
                                                    f'{canon(om.get("rederivable_reasons"))[:300]}, '
                                                    f'not recorded at all {sorted(missing)}, recorded without support {sorted(extra)}')
        for code, r in render(dict(derived, **{c: FACT_DETAILS[c] for c in trace['facts']})).items():
            if code in recorded and canon(recorded[code]) != canon(r):
                add(findings, 'REASONS_NOT_REPRODUCED', f'{code}: the recorded details do not follow from the evidence or the recorded facts')
        for k, v in list(recorded_stats(stats).items()) + [('exe_report', stats.get('exe_report'))]:
            if canon(v) != canon(rep if k == 'exe_report' else og.get(k)):
                add(findings, 'REASONS_NOT_REPRODUCED', f'{k} does not follow from the evidence')
    return og, om, derived, stats


def cmd_revalidate(a):
    """Diagnostic only: no outcome of this command is acceptance, and none of its exit statuses is 0."""
    os.makedirs(a.out)
    findings, derived, stats, og, om, trace = {}, {}, {}, {}, {}, {'ran': [], 'facts': set()}
    substituted = {n: p for n, p in (('results.jsonl', a.results), ('stdout.txt', a.stdout)) if a.research_control and p}
    raw = {}
    for n in ('GATE.json', 'run-manifest.json') + MANDATORY_EVIDENCE:  # each input is read exactly once, here
        try:
            raw[n] = read_or_none(substituted.get(n, os.path.join(a.run_dir, n)))
        except OSError as e:
            add(findings, 'ORIGINAL_EVIDENCE_INVALID', f'{n}: {type(e).__name__}: {e}')
            raw[n] = None
        if n in ('GATE.json', 'run-manifest.json') and raw[n] is not None and len(raw[n]) > EVIDENCE_READ_CAP:
            add(findings, 'ORIGINAL_EVIDENCE_INVALID', f'{n}: longer than {EVIDENCE_READ_CAP} bytes')  # a prefix could parse
            raw[n] = None
    try:
        og, om, derived, stats = inspect_run(raw, substituted, findings, trace)
    except Exception:
        add(findings, 'GATE_INTERNAL_ERROR', traceback.format_exc()[-2000:])
    outcome = {'PASS': 'CONSISTENT', 'INCOMPLETE': 'NOT_ESTABLISHED'}.get(verdict_of(findings), 'INCONSISTENT')
    original = og.get('execution_verdict')
    out = {'schema': INSPECTION_SCHEMA, 'gate_version': GATE_VERSION, 'written_at': now(),
           'run_class': 'research-inspection' if a.research_control else 'diagnostic-inspection',
           'acceptance_verdict': 'NOT_ACCEPTANCE', 'diagnostic_outcome': outcome, 'findings': render(findings),
           'original': {k: og.get(k) for k in SHARED_KEYS + ('acceptance_verdict',)},
           'rederived': dict(recorded_stats(stats), execution_verdict=verdict_of(set(derived) | trace['facts']) if stats else None,
                             reasons=render(derived)),
           'reason_basis': {'evidence': sorted(set(derived) - FACT_REASONS), 'recorded_facts': sorted((set(derived) & FACT_REASONS) | trace['facts']),
                            'unconfirmed_claims': sorted(set(om['reasons'] if isinstance(om.get('reasons'), dict) else ()) - set(derived) - trace['facts'])},
           'inspected_run_dir': os.path.realpath(a.run_dir), 'substituted_inputs': sorted(substituted),
           'inspecting_gate_sha256': sha256_file(os.path.realpath(__file__)),
           'inputs_sha256': {n: None if b is None else sha256_bytes(b) for n, b in raw.items()},
           'inspection_scope': {'checked': [text for k, text in STEPS.items() if k in trace['ran']],
                                'not_run': [text for k, text in STEPS.items() if k not in trace['ran']],
                                'not_checked': list(NOT_CHECKED) + [f'{n}: replaced for this inspection, so not compared with its recorded hash'
                                                                    for n in sorted(substituted)]}}
    write_json_x(os.path.join(a.out, 'REVALIDATION.json'), out)
    print(f'AIPET_GATE run_class={out["run_class"]} diagnostic={outcome} original_execution={original} '
          f'acceptance=NOT_ACCEPTANCE findings={ {k: len(d) for k, d in sorted(findings.items())} }')
    clean = outcome == 'CONSISTENT' and not a.research_control and om.get('run_class') == 'formal' and original == 'PASS'
    return EXIT_RECORD_CONSISTENT if clean else EXIT_NOT_ACCEPTED


def main(argv=None):
    ap = argparse.ArgumentParser(prog='aipet_gate', description=__doc__.split('\n')[0])
    sp = ap.add_subparsers(dest='cmd', required=True)
    for name in ('run', 'nc-run'):
        r = sp.add_parser(name)
        r.add_argument('--candidate', required=True)
        r.add_argument('--base', required=True, help='full id of the trusted base commit, in the candidate repository')
        r.add_argument('--policy', required=True)
        r.add_argument('--trust-mode', required=True, choices=TRUST_MODES)
        r.add_argument('--builder', default='swift', choices=('swift', 'swiftpm-wrapper'))
        r.add_argument('--out', required=True)
        r.add_argument('--work', required=True)
        r.add_argument('--label', default='')
    nc = sp.choices['nc-run']
    nc.add_argument('--expect', action='append', default=[], required=True)
    nc.add_argument('--expect-failed-test', action='append', default=[])
    nc.add_argument('--nc-allow-existing-build', action='store_true')
    nc.add_argument('--nc-substitute-binary')
    nc.add_argument('--nc-override-nonce')
    nc.add_argument('--nc-inject-env', action='append', default=[])
    nc.add_argument('--nc-preexisting-results')
    nc.add_argument('--nc-mutate-resource-after-exit')
    nc.add_argument('--nc-timeout', type=int)
    v = sp.add_parser('revalidate')
    v.add_argument('--run-dir', required=True)
    v.add_argument('--out', required=True)
    v.add_argument('--research-control', action='store_true')
    v.add_argument('--results')
    v.add_argument('--stdout')
    a = ap.parse_args(argv)
    if a.cmd == 'revalidate' and (a.results or a.stdout) and not a.research_control:
        ap.error('--results/--stdout substitute evidence and require --research-control')
    return {'run': cmd_run, 'nc-run': cmd_nc_run, 'revalidate': cmd_revalidate}[a.cmd](a)


if __name__ == '__main__':
    sys.exit(main())

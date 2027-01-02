#!/usr/bin/env python3
"""Validator-level controls for aipet_gate (stdlib unittest). Run: python3 -I Scripts/verification/test_aipet_gate.py

These are synthetic controls: they prove the gate's classification of malformed, contradictory or forged-looking
evidence (V-G1..V-G5, V-G9..V-G11). They do not execute Swift: the scope and inspection tests drive the real pipeline
with stand-in build commands and a stand-in test binary. Executable controls against the real test binary
(substituted binary, nonce override, resource drift, identity change, scope rejection, mutation kills) are run
separately with `aipet_gate.py nc-run` and recorded outside this file.
"""
import contextlib
import importlib.util
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location('aipet_gate', os.path.join(HERE, 'aipet_gate.py'))
G = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(G)

NONCE = 'a' * 32
EXE = '/opt/fake/usagecore-tests'
EXE_SHA = 'b' * 64
LIMITS = {'max_record_bytes': 65536, 'max_results_bytes': 1 << 20, 'max_stdout_bytes': 1 << 20}
TESTS = [('SuiteA', 'testOne', 'pass', 3), ('SuiteA', 'testTwo', 'pass', 1), ('SuiteB', 'testCond', 'skip', 0)]


def rec(**kw):
    return json.dumps(kw, sort_keys=True, separators=(',', ':'))


def make_run(tests=TESTS, pid=4242, ppid=777, exit_code=None):
    """Builds ledger + stdout exactly as TestHarness.swift writes them."""
    lines = [rec(kind='start', pid=pid, ppid=ppid, exe=EXE, exe_sha256=EXE_SHA, bench_env=False)]
    out, suite, total_a, total_f = [], None, 0, 0
    for s, t, st, a in tests:
        if s != suite:
            out.append(f'▸ {s}')
            suite = s
        lines.append(rec(kind='begin', suite=s, test=t))
        f = 1 if st == 'fail' else 0
        r = dict(kind='result', suite=s, test=t, status=st, assertions=a, failures=f)
        if st == 'skip':
            r['skip_reason'] = 'precondition missing'
            out.append(f'  ⤼ {t} — skipped: precondition missing')
        elif st == 'fail':
            out.append(f'  ✗ {t} — boom  (X.swift:1)')
        else:
            out.append(f'  ✓ {t}')
        lines.append(rec(**r))
        total_a += a
        total_f += f
    verdict = 'PASS' if total_f == 0 else 'FAIL'
    lines.append(rec(kind='end', tests=len(tests), assertions=total_a, failures=total_f, verdict=verdict))
    out.append(G.SEPARATOR)
    out.append(f'PASS — {total_a} assertions' if verdict == 'PASS' else f'FAIL — {total_f} failure(s) across {total_a} assertions')
    return lines, out, (0 if verdict == 'PASS' else 1) if exit_code is None else exit_code


def seal(lines):
    """Adds v/nonce/seq the way the harness does (seq = line index)."""
    sealed = []
    for i, ln in enumerate(lines):
        o = json.loads(ln)
        o.update(v=2, nonce=NONCE, seq=i)
        sealed.append(json.dumps(o, sort_keys=True, separators=(',', ':')))
    return sealed


def exp(exit_code, **over):
    e = {'nonce': NONCE, 'child_pid': 4242, 'gate_pid': 777, 'exe_realpath': os.path.realpath(EXE), 'exe_sha256': EXE_SHA,
         'exit_code': exit_code, 'timed_out': False, 'timeout_s': 60, 'limits': LIMITS, 'leftover_group_processes': False,
         'registered': [['SuiteA', 'testOne'], ['SuiteA', 'testTwo'], ['SuiteB', 'testCond']],
         'required': [['SuiteA', 'testOne'], ['SuiteA', 'testTwo']], 'conditional': [['SuiteB', 'testCond']]}
    e.update(over)
    return e


def evaluate(ledger_lines, stdout_lines, exit_code, raw_ledger=None, raw_stdout=None, **over):
    reasons = {}
    lb = raw_ledger if raw_ledger is not None else ('\n'.join(ledger_lines) + '\n').encode()
    sb = raw_stdout if raw_stdout is not None else ('\n'.join(stdout_lines) + '\n').encode()
    G.validate_evidence(lb, sb, exp(exit_code, **over), reasons)
    return G.verdict_of(reasons), reasons


def mutate(lines, idx, **changes):
    o = json.loads(lines[idx])
    for k, v in changes.items():
        if v is KeyError:
            o.pop(k, None)
        else:
            o[k] = v
    out = list(lines)
    out[idx] = json.dumps(o, sort_keys=True, separators=(',', ':'))
    return out


class Baseline(unittest.TestCase):
    def test_valid_synthetic_run_passes(self):
        l, o, x = make_run()
        v, r = evaluate(seal(l), o, x)
        self.assertEqual(v, 'PASS', r)
        self.assertIn('CONDITIONAL_SKIPPED', r)  # visible, never counted as an executed oracle


class OwnerReproducedCases(unittest.TestCase):
    """§4.2: the six validator-level observations reproduced on the historical gate."""

    def setUp(self):
        l, self.o, self.x = make_run()
        self.l = seal(l)

    def test_bool_assertions_is_invalid(self):
        v, r = evaluate(mutate(self.l, 2, assertions=True), self.o, self.x)
        self.assertEqual(v, 'INVALID')
        self.assertIn('RECORD_TYPE', r)

    def test_string_assertions_is_invalid(self):
        v, r = evaluate(mutate(self.l, 2, assertions='1'), self.o, self.x)
        self.assertEqual(v, 'INVALID')
        self.assertIn('RECORD_TYPE', r)

    def test_duplicate_stdout_terminal_is_invalid(self):
        o = self.o + [G.SEPARATOR, self.o[-1]]
        v, r = evaluate(self.l, o, self.x)
        self.assertEqual(v, 'INVALID')
        self.assertIn('STDOUT_DUPLICATE_TERMINAL', r)

    def test_negative_start_pid_is_invalid(self):
        v, r = evaluate(mutate(self.l, 0, pid=-5), self.o, self.x)
        self.assertEqual(v, 'INVALID')
        self.assertIn('RECORD_RANGE', r)

    def test_unknown_reason_code_is_not_pass(self):
        self.assertEqual(G.verdict_of({'SOME_NEW_ERROR': ['x']}), 'INVALID')
        self.assertEqual(G.verdict_of({'CONDITIONAL_SKIPPED': ['x'], 'SOME_NEW_ERROR': ['x']}), 'INVALID')


class StrictJson(unittest.TestCase):
    def code(self, raw):
        with self.assertRaises(G.GateError) as cm:
            G.strict_loads(raw)
        return cm.exception.code

    def test_rejections(self):
        self.assertEqual(self.code(b'{"a":1,"a":2}'), 'RECORD_DUPLICATE_KEY')
        self.assertEqual(self.code(b'{"cost":1,"c\\u006fst":2}'), 'RECORD_DUPLICATE_KEY')
        self.assertEqual(self.code(b'{"a":{"b":1,"b":1}}'), 'RECORD_DUPLICATE_KEY')
        self.assertEqual(self.code(b'{"a":NaN}'), 'RECORD_MALFORMED')
        self.assertEqual(self.code(b'{"a":-Infinity}'), 'RECORD_MALFORMED')
        self.assertEqual(self.code(b'{"a":1.0}'), 'RECORD_TYPE')
        self.assertEqual(self.code(b'{"a":1e3}'), 'RECORD_TYPE')
        self.assertEqual(self.code(b'{"a":"\xff"}'), 'RECORD_MALFORMED')
        self.assertEqual(self.code('﻿{"a":1}'.encode()), 'RECORD_MALFORMED')
        self.assertEqual(self.code(b'{"a":1} trailing'), 'RECORD_MALFORMED')
        self.assertEqual(self.code(b'[' * 100000), 'RECORD_MALFORMED')

    def test_valid_integers_survive(self):
        self.assertEqual(G.strict_loads(b'{"a":0,"b":-0,"c":9223372036854775807}'), {'a': 0, 'b': 0, 'c': G.INT_MAX})


class BoundedEvidenceRead(unittest.TestCase):
    def test_an_oversized_file_is_read_only_up_to_the_cap_and_still_rejected(self):
        d, saved = tempfile.mkdtemp(), G.EVIDENCE_READ_CAP
        try:
            G.EVIDENCE_READ_CAP = 1000
            p = os.path.join(d, 'stdout.txt')
            with open(p, 'wb') as f:
                f.write(b'y' * 5000)
            raw = G.read_or_none(p)
            self.assertEqual(len(raw), 1001)
            # at the largest limit a policy may set, the capped read is still longer than the limit
            v, r = evaluate([], [], 0, raw_ledger=b'x' * 1001, raw_stdout=raw,
                            limits=dict(LIMITS, max_results_bytes=1000, max_stdout_bytes=1000))
            self.assertIn('RESULTS_OVERSIZE', r)
            self.assertIn('STDOUT_OVERSIZE', r)
            with open(p, 'wb') as f:
                f.write(b'y' * 1000)
            self.assertEqual(len(G.read_or_none(p)), 1000)
        finally:
            G.EVIDENCE_READ_CAP = saved
            shutil.rmtree(d)


class RecordSchema(unittest.TestCase):
    def setUp(self):
        l, self.o, self.x = make_run()
        self.l = seal(l)

    def expect(self, lines, code, state='INVALID', stdout=None):
        v, r = evaluate(lines, stdout or self.o, self.x)
        self.assertIn(code, r, r)
        self.assertEqual(v, state, r)

    def test_type_and_range(self):
        self.expect(mutate(self.l, 2, assertions=-1), 'RECORD_RANGE')
        self.expect(mutate(self.l, 2, failures=False), 'RECORD_TYPE')
        self.expect(mutate(self.l, 2, assertions=G.INT_MAX + 1), 'RECORD_RANGE')
        self.expect(mutate(self.l, 0, pid=0), 'RECORD_RANGE')
        self.expect(mutate(self.l, 0, ppid=True), 'RECORD_TYPE')
        self.expect(mutate(self.l, 0, bench_env=0), 'RECORD_TYPE')
        self.expect(mutate(self.l, 2, seq='2'), 'RECORD_TYPE')
        self.expect(mutate(self.l, 2, v=True), 'RECORD_TYPE')

    def test_keys_kinds_versions(self):
        self.expect(mutate(self.l, 2, extra=1), 'RECORD_UNEXPECTED_KEY')
        self.expect(mutate(self.l, 2, failures=KeyError), 'RECORD_MISSING_KEY')
        self.expect(mutate(self.l, 2, kind='resultt'), 'RECORD_UNKNOWN_KIND')
        self.expect(mutate(self.l, 2, v=1), 'RECORD_VERSION')
        self.expect(mutate(self.l, 1, nonce='c' * 32), 'NONCE_MISMATCH')
        self.expect(mutate(self.l, 1, nonce='A' * 32), 'RECORD_TYPE')
        self.expect(mutate(self.l, 3, seq=99), 'RECORD_SEQUENCE')
        self.expect(['[1,2]'] + self.l[1:], 'RECORD_MALFORMED')

    def test_identity_and_status_semantics(self):
        self.expect(mutate(self.l, 1, suite=''), 'RECORD_IDENTITY')
        self.expect(mutate(self.l, 2, test='test One'), 'RECORD_IDENTITY')
        self.expect(mutate(self.l, 2, status='ok'), 'RECORD_TYPE')
        self.expect(mutate(self.l, 2, failures=1), 'RECORD_INCONSISTENT')
        self.expect(mutate(self.l, 2, status='fail'), 'RECORD_INCONSISTENT')
        self.expect(mutate(self.l, 6, skip_reason=KeyError), 'RECORD_INCONSISTENT')
        self.expect(mutate(self.l, 2, skip_reason='x'), 'RECORD_INCONSISTENT')
        self.expect(mutate(self.l, 7, verdict='FAIL'), 'RECORD_INCONSISTENT')
        self.expect(mutate(self.l, 7, verdict='MAYBE'), 'RECORD_TYPE')

    def test_end_totals_must_match(self):
        self.expect(mutate(self.l, 7, assertions=5), 'RECORD_INCONSISTENT')
        self.expect(mutate(self.l, 7, tests=4), 'RECORD_INCONSISTENT')

    def test_oversize(self):
        big = mutate(self.l, 6, skip_reason='x' * 70000)
        self.expect(big, 'RECORD_MALFORMED')
        v, r = evaluate(self.l, self.o, self.x, raw_ledger=b'x' * (LIMITS['max_results_bytes'] + 1))
        self.assertEqual(v, 'INVALID')
        self.assertIn('RESULTS_OVERSIZE', r)


class TerminalUniqueness(unittest.TestCase):
    """V-G2."""

    def setUp(self):
        l, self.o, self.x = make_run()
        self.l = seal(l)

    def test_duplicate_end_and_records_after_end(self):
        extra = json.loads(self.l[-1])
        extra['seq'] = len(self.l)
        v, r = evaluate(self.l + [json.dumps(extra, sort_keys=True)], self.o, self.x)
        self.assertEqual(v, 'INVALID')
        self.assertIn('DUPLICATE_TERMINAL', r)
        self.assertIn('RECORD_AFTER_END', r)

    def test_invalid_end_hidden_before_valid_end(self):
        bad = mutate(self.l, 7, assertions='4')  # an invalid terminal record...
        good = json.loads(self.l[7])
        good['seq'] = 8  # ...followed by a valid-looking one
        v, r = evaluate(bad + [json.dumps(good, sort_keys=True)], self.o, self.x)
        self.assertEqual(v, 'INVALID', r)

    def test_duplicate_start(self):
        l, _, _ = make_run()
        v, r = evaluate(seal([l[0], l[0]] + l[1:]), self.o, self.x)
        self.assertEqual(v, 'INVALID')
        self.assertIn('DUPLICATE_START', r)

    def test_truncated_ledger_and_missing_terminal(self):
        raw = ('\n'.join(self.l[:-1]) + '\n' + self.l[-1][:20]).encode()
        v, r = evaluate(None, self.o, self.x, raw_ledger=raw)
        self.assertEqual(v, 'INCOMPLETE')
        self.assertIn('RECORD_TRUNCATED', r)
        self.assertIn('NO_TERMINAL', r)

    def test_crash_inside_test(self):
        v, r = evaluate(self.l[:4], self.o[:3], None)
        self.assertEqual(v, 'INCOMPLETE')
        self.assertIn('CRASHED_IN_TEST', r)
        self.assertIn('STDOUT_NO_TERMINAL', r)

    def test_missing_and_empty_ledger(self):
        reasons = {}
        G.validate_evidence(None, ('\n'.join(self.o) + '\n').encode(), exp(0), reasons)
        self.assertIn('RESULTS_MISSING', reasons)
        self.assertNotEqual(G.verdict_of(reasons), 'PASS')
        v, r = evaluate(None, self.o, 0, raw_ledger=b'')
        self.assertNotEqual(v, 'PASS')

    def test_stdout_rules(self):
        v, r = evaluate(self.l, self.o + ['late line'], self.x)
        self.assertEqual(v, 'INVALID')
        self.assertIn('STDOUT_AFTER_TERMINAL', r)
        v, r = evaluate(self.l, self.o[:-2] + [self.o[-1]], self.x)
        self.assertIn('STDOUT_TERMINAL_FORM', r)
        v, r = evaluate(self.l, None, self.x, raw_stdout=('\n'.join(self.o)).encode())
        self.assertIn('STDOUT_TRUNCATED', r)
        self.assertEqual(v, 'INCOMPLETE')
        v, r = evaluate(self.l, self.o[:-1] + ['PASS — 3 assertions'], self.x)
        self.assertEqual(v, 'INVALID')
        self.assertIn('STDOUT_MISMATCH', r)
        early = self.o[:2] + [G.SEPARATOR, 'FAIL — 1 failure(s) across 1 assertions'] + self.o[2:]
        v, r = evaluate(self.l, early, self.x)
        self.assertEqual(v, 'INVALID')  # a valid final summary cannot hide an earlier contradictory one
        v, r = evaluate(self.l, None, self.x, raw_stdout=b'\xff\xfe\n')
        self.assertEqual(v, 'INVALID')

    def test_cross_channel(self):
        o = [x.replace('⤼ testCond — skipped: precondition missing', '✓ testCond') for x in self.o]
        v, r = evaluate(self.l, o, self.x)
        self.assertEqual(v, 'INVALID')
        self.assertIn('CHANNEL_MISMATCH', r)


class ExecutionIdentity(unittest.TestCase):
    """V-G3: self-reported identity is checked against facts the gate observed itself."""

    def setUp(self):
        l, self.o, self.x = make_run()
        self.l = seal(l)

    def test_identity_mismatches(self):
        for change, code in (({'pid': 4243}, 'PID_MISMATCH'), ({'ppid': 778}, 'PPID_MISMATCH'),
                             ({'exe': '/opt/other/usagecore-tests'}, 'EXE_PATH_MISMATCH'),
                             ({'exe_sha256': 'c' * 64}, 'EXE_SELF_REPORT_MISMATCH'),
                             ({'bench_env': True}, 'ENV_FORBIDDEN')):
            v, r = evaluate(mutate(self.l, 0, **change), self.o, self.x)
            self.assertEqual(v, 'INVALID', change)
            self.assertIn(code, r)

    def test_matching_self_report_alone_is_not_enough(self):
        # identical self-report, but the gate observed a different child: still INVALID
        v, r = evaluate(self.l, self.o, self.x, child_pid=9999)
        self.assertIn('PID_MISMATCH', r)
        self.assertEqual(v, 'INVALID')

    def test_exit_status_must_be_explainable(self):
        for code in (1, -9, None, 2):
            v, r = evaluate(self.l, self.o, code)
            self.assertEqual(v, 'INVALID', code)
            self.assertIn('EXIT_MISMATCH', r)

    def test_timeout_is_never_pass(self):
        v, r = evaluate(self.l, self.o, self.x, timed_out=True)
        self.assertIn('TIMEOUT', r)
        self.assertNotEqual(v, 'PASS')


class Accounting(unittest.TestCase):
    """§4.4: required / conditional / not-executed oracles."""

    def run_tests(self, tests, **over):
        l, o, x = make_run(tests)
        return evaluate(seal(l), o, x, **over)

    def test_required_outcomes(self):
        v, r = self.run_tests([('SuiteA', 'testOne', 'skip', 0), ('SuiteA', 'testTwo', 'pass', 1), ('SuiteB', 'testCond', 'skip', 0)])
        self.assertEqual((v, 'REQUIRED_SKIPPED' in r), ('INCOMPLETE', True))
        v, r = self.run_tests([('SuiteA', 'testOne', 'pass', 0), ('SuiteA', 'testTwo', 'pass', 1), ('SuiteB', 'testCond', 'skip', 0)])
        self.assertEqual((v, 'REQUIRED_VACUOUS' in r), ('INCOMPLETE', True))
        v, r = self.run_tests([('SuiteA', 'testOne', 'fail', 2), ('SuiteA', 'testTwo', 'pass', 1), ('SuiteB', 'testCond', 'skip', 0)])
        self.assertEqual((v, 'REQUIRED_FAILED' in r), ('FAIL', True))
        v, r = self.run_tests([('SuiteA', 'testOne', 'pass', 1), ('SuiteB', 'testCond', 'skip', 0)])
        self.assertEqual((v, 'REQUIRED_NOT_EXECUTED' in r), ('INCOMPLETE', True))

    def test_conditional_outcomes(self):
        v, r = self.run_tests([('SuiteA', 'testOne', 'pass', 1), ('SuiteA', 'testTwo', 'pass', 1), ('SuiteB', 'testCond', 'pass', 2)])
        self.assertEqual((v, 'CONDITIONAL_EXECUTED' in r), ('PASS', True))
        v, r = self.run_tests([('SuiteA', 'testOne', 'pass', 1), ('SuiteA', 'testTwo', 'pass', 1), ('SuiteB', 'testCond', 'fail', 1)])
        self.assertEqual((v, 'CONDITIONAL_FAILED' in r), ('FAIL', True))
        v, r = self.run_tests([('SuiteA', 'testOne', 'pass', 1), ('SuiteA', 'testTwo', 'pass', 1), ('SuiteB', 'testCond', 'pass', 0)])
        self.assertEqual((v, 'CONDITIONAL_VACUOUS' in r), ('INCOMPLETE', True))

    def test_unexpected_and_duplicate_execution(self):
        v, r = self.run_tests(TESTS + [('SuiteC', 'testRogue', 'pass', 1)])
        self.assertEqual((v, 'UNEXPECTED_EXECUTION' in r), ('INVALID', True))
        v, r = self.run_tests(TESTS + [('SuiteA', 'testOne', 'pass', 1)])
        self.assertEqual((v, 'DUPLICATE_EXECUTION' in r), ('INVALID', True))

    def test_implicit_skip_marker(self):
        l, o, x = make_run()
        for marker in ('  ⚪ something skipped — env missing', 'Skipping: ACL not enforced', 'MX18 SKIP (root)',
                       '  略過:權限未生效'):
            v, r = evaluate(seal(l), o[:2] + [marker] + o[2:], x)
            self.assertEqual((v, 'IMPLICIT_SKIP_MARKER' in r), ('INCOMPLETE', True), marker)
        # a test NAME containing "Skipped" on the harness's own result line is not a marker
        l2, o2, x2 = make_run([('SuiteA', 'testOne', 'pass', 1), ('SuiteA', 'testCompactSkippedWhenRaw', 'pass', 1),
                               ('SuiteB', 'testCond', 'skip', 0)])
        v, r = evaluate(seal(l2), o2, x2, registered=[['SuiteA', 'testOne'], ['SuiteA', 'testCompactSkippedWhenRaw'],
                                                      ['SuiteB', 'testCond']],
                        required=[['SuiteA', 'testOne'], ['SuiteA', 'testCompactSkippedWhenRaw']])
        self.assertEqual(v, 'PASS', r)


class Classification(unittest.TestCase):
    """V-G4: the classification mechanism itself."""

    def test_every_emitted_code_is_classified(self):
        with open(os.path.join(HERE, 'aipet_gate.py'), encoding='utf-8') as f:
            src = f.read()
        codes = set(re.findall(r"(?:add\(\w+, |GateError\(|\.append\(\(|return \[\()'([A-Z][A-Z0-9_]+)'", src))
        codes |= set(re.findall(r"'([A-Z][A-Z0-9_]+)' if ", src)) | set(re.findall(r" else '([A-Z][A-Z0-9_]+)'", src))
        verdict_names = set(G.SEVERITY) | {'INFO', 'NOT_REJECTED', 'MECHANISM_NOT_DEMONSTRATED', 'REJECTED_AS_EXPECTED',
                                           'OWNER_ACCEPTANCE_REQUIRED', 'NOT_ACCEPTANCE', 'ACCEPTED', 'UNDETERMINED',
                                           'REJECTED_BEFORE_BUILD', 'REJECTED_BEFORE_EXECUTION', 'REJECTED_AFTER_EXECUTION'}
        self.assertEqual(verdict_names & set(G.REASON_STATE), set())  # no reason code shadows a verdict name
        codes -= verdict_names
        self.assertGreater(len(codes), 50)  # the scan must actually find the emitted codes
        self.assertEqual(sorted(codes - set(G.REASON_STATE)), [])
        self.assertEqual(sorted((G.STOP_BEFORE_BUILD | G.INFRASTRUCTURE) - set(G.REASON_STATE)), [])

    def test_states_and_order(self):
        self.assertEqual(G.verdict_of({}), 'PASS')
        self.assertEqual(G.verdict_of({'CONDITIONAL_SKIPPED': ['x']}), 'PASS')
        self.assertEqual(G.verdict_of({'REQUIRED_SKIPPED': ['x'], 'REQUIRED_FAILED': ['y']}), 'FAIL')
        self.assertEqual(G.verdict_of({'REQUIRED_FAILED': ['y'], 'RECORD_TYPE': ['z']}), 'INVALID')
        self.assertEqual(set(G.REASON_STATE.values()), {'INVALID', 'FAIL', 'INCOMPLETE', 'INFO'})
        self.assertEqual(len(G.REASON_STATE), sum(len(v.split()) for v in G._TABLE.values()))  # no duplicates

    def test_stop_sets_are_classified_non_pass_and_disjoint(self):
        stops = G.STOP_BEFORE_BUILD | G.STOP_BEFORE_EXECUTION
        self.assertEqual(sorted(stops - set(G.REASON_STATE)), [])
        self.assertEqual(G.STOP_BEFORE_BUILD & G.STOP_BEFORE_EXECUTION, set())
        self.assertEqual(sorted(c for c in stops if G.REASON_STATE[c] == 'INFO'), [])


SAMPLE_MAIN = '''
let a = SuiteA()
runSuite("SuiteA", [
    ("testOne", a.testOne),
    // ("testGone", a.testGone),
    ("testTwo", a.testTwo),
])
let n = Outer.Inner()
runSuite("Outer.Inner", [])
'''


class Registrations(unittest.TestCase):
    """V-G9."""

    def test_parse(self):
        regs = G.parse_registrations(SAMPLE_MAIN.replace('runSuite("Outer.Inner", [])', ''))
        self.assertEqual([(r['suite'], r['test'], r['class'], r['method']) for r in regs],
                         [('SuiteA', 'testOne', 'SuiteA', 'testOne'), ('SuiteA', 'testTwo', 'SuiteA', 'testTwo')])
        regs = G.parse_registrations('let x = Outer.Inner()\nrunSuite("Inner", [("testA", x.testA)])\n')
        self.assertEqual(regs[0]['class'], 'Outer.Inner')

    def test_unparseable_fails_closed(self):
        for src in ('let a = A()\nrunSuite("A", [("testX", { a.testX() })])\n',
                    'let a = A()\nlet s = "A"\nrunSuite(s, [("testX", a.testX)])\n',
                    'runSuite("A", [("testX", b.testX)])\n',
                    'let a = A()\nlet a = B()\nrunSuite("A", [("testX", a.testX)])\n'):
            with self.assertRaises(G.GateError) as cm:
                G.parse_registrations(src)
            self.assertEqual(cm.exception.code, 'REGISTRATION_UNPARSED', src)

    def test_string_literals_end_where_swift_ends_them(self):
        """A raw literal that is closed on the line where it opens is a single-line one, even if it starts with three quotes. Taking it for
        a multi-line one hides the code after it, so an ordinary candidate would be rejected (DISCOVERY_DISAGREEMENT)."""
        after = 'func testAfter() {}'
        for literal in ('#""""#', '#"""#', '#"""x"""#', '##"""a"#b"##', '#"\\n"#', '"\\"\\""', '""', '#""#', '"a\\(b("c"))"', '#"a\\#(b("c"))"#', '"""\n  func testInside() {}\n  """',
                        '#"""\n  func testInside() {} "# \n  """#', '##"""\n  """# func testInside() {}\n  """##'):
            code = G.strip_swift(f'let x = {literal}\n{after}\n', blank_strings=True)
            self.assertEqual(re.findall(r'func (\w+)', code), ['testAfter'], literal)
        regs = G.parse_registrations('let a = A()\nlet quote = #"""#\nrunSuite("A", [("testX", a.testX)])\nlet pair = #""""#\n')
        self.assertEqual([r['test'] for r in regs], ['testX'])

    def reg(self, suite, test, cls, method=None, var='v'):
        return {'suite': suite, 'test': test, 'var': var, 'method': method or test, 'class': cls}

    def test_inventory_rules(self):
        base = [self.reg('A', 'testX', 'A'), self.reg('A', 'testY', 'A')]
        r = {}
        G.check_registrations(base, [self.reg('A', 'testX', 'A')], [], r)
        self.assertIn('REQUIRED_NOT_REGISTERED', r)
        r = {}
        G.check_registrations(base, [self.reg('A', 'testX', 'B'), self.reg('A', 'testY', 'A')], [], r)
        self.assertIn('TEST_IDENTITY_CHANGED', r)  # same suite and method name, different declaring type
        self.assertIn('SUITE_CLASS_MISMATCH', r)
        r = {}
        G.check_registrations(base, base + [self.reg('A', 'testX', 'A')], [], r)
        self.assertIn('DUPLICATE_REGISTRATION', r)
        r = {}
        G.check_registrations([], [self.reg('A', 'testZ', 'A', method='testW')], [], r)
        self.assertIn('REGISTRATION_NAME_MISMATCH', r)
        with self.assertRaises(G.GateError):
            G.check_registrations(base, base, [{'suite': 'A', 'test': 'testQ'}], {})
        r = {}
        reg, req, cond, seen = G.check_registrations(base, base + [self.reg('A', 'testNew', 'A')],
                                                     [{'suite': 'A', 'test': 'testY'}], r)
        self.assertEqual(r, {})
        self.assertEqual(req, [('A', 'testNew'), ('A', 'testX')])  # new registrations are required too
        self.assertEqual(cond, [('A', 'testY')])

    def test_binary_discovery_rules(self):
        seen = {('A', 'testX'): self.reg('A', 'testX', 'A')}
        r = {}
        G.check_binary_discovery(seen, {'A.testX'}, ['testX'], r)
        self.assertEqual(r, {})  # declared in an extension of A: same mangled identity, accepted
        r = {}
        G.check_binary_discovery(seen, {'A.testX', 'A.Nested.testHidden'}, ['testHidden', 'testX'], r)
        self.assertIn('UNREGISTERED_DECLARED_TEST', r)
        r = {}
        G.check_binary_discovery(seen, {'B.testX'}, ['testX'], r)
        self.assertIn('REGISTRATION_TARGET_UNRESOLVED', r)
        self.assertIn('UNREGISTERED_DECLARED_TEST', r)
        r = {}
        G.check_binary_discovery(seen, {'A.testX'}, ['testX', 'testY'], r)
        self.assertIn('DISCOVERY_DISAGREEMENT', r)


class Policy(unittest.TestCase):
    def test_repository_policy_loads(self):
        p, digest = G.load_policy(os.path.join(HERE, 'policy.json'))
        self.assertEqual(p['record_version'], G.RECORD_VERSION)
        self.assertEqual(len(digest), 64)

    def test_repository_policy_covers_the_trust_inputs(self):
        p, _ = G.load_policy(os.path.join(HERE, 'policy.json'))
        self.assertEqual(p['protected_paths'], ['.gitattributes', '.github', 'Scripts/.gitattributes', 'Scripts/verification', 'Sources/.gitattributes',
                                                'Sources/usagecore-tests/.gitattributes', 'Sources/usagecore-tests/TestHarness.swift'])
        above = {d for rel in p['protected_paths'] + p['build_inputs'] + [p['test_main']] for d in (rel.rsplit('/', n)[0] if '/' in rel else ''
                                                                                                  for n in range(1, rel.count('/') + 1))} | {''}
        self.assertEqual({os.path.join(d, '.gitattributes') for d in above} - set(p['protected_paths']), set())  # they decide what `git archive` extracts
        self.assertEqual(p['build_inputs'], ['Package.swift', 'Package@swift-*.swift', 'Package.resolved', '.swift-version', '.swiftpm',
                                             'Scripts/swiftpm.sh'])
        with open(os.path.join(HERE, '..', '..', 'docs', 'verification', 'VERIFICATION-GATE.md'), encoding='utf-8') as f:
            doc = f.read()
        for rel in p['protected_paths'] + p['build_inputs']:
            self.assertTrue(re.search('`' + re.escape(rel) + '/?`', doc), f'{rel} is not documented')

    def test_malformed_policies_rejected(self):
        with open(os.path.join(HERE, 'policy.json'), 'rb') as f:
            good = json.loads(f.read())
        d = tempfile.mkdtemp()
        try:
            variants = [dict(good, extra=1), dict(good, timeout_seconds='60'),
                        dict(good, conditional=[{'suite': 'A', 'test': 'testX'}]),
                        dict(good, record_version=1), dict(good, limits={'max_record_bytes': True}),
                        dict(good, limits=dict(good['limits'], max_stdout_bytes=G.EVIDENCE_READ_CAP + 1))]
            variants += [dict(good, **{k: good[k] + [bad]}) for k in ('build_inputs', 'protected_paths')  # would protect nothing
                         for bad in ('', 5, '/etc', '../x', 'a//b', '.github/', './x', 'a/*/b')]
            for i, v in enumerate(variants):
                p = os.path.join(d, f'p{i}.json')
                with open(p, 'w') as f:
                    json.dump(v, f)
                with self.assertRaises(G.GateError) as cm:
                    G.load_policy(p)
                self.assertEqual(cm.exception.code, 'POLICY_INVALID', v)
            p = os.path.join(d, 'dup.json')
            with open(p, 'w') as f:
                f.write('{"schema": "x", "schema": "y"}')
            with self.assertRaises(G.GateError):
                G.load_policy(p)
        finally:
            shutil.rmtree(d)


# The stand-in test binary: writes the ledger and stdout the way TestHarness.swift does. Like Foundation's
# resolvingSymlinksInPath, it reports /private/tmp/x as /tmp/x. MODE is replaced per test.
STAND_IN = """#!%s -I
import hashlib, json, os, subprocess, sys
mode, exe, seq = 'MODE', sys.argv[0], 0
with open(exe, 'rb') as f:
    digest = hashlib.sha256(f.read()).hexdigest()
with open(os.environ['AIPET_TEST_RESULTS'], 'x') as ledger:
    def emit(**o):
        global seq
        ledger.write(json.dumps(dict(o, v=2, nonce=os.environ['AIPET_TEST_NONCE'], seq=seq), sort_keys=True) + '\\n')
        seq += 1
    failures = 1 if mode == 'fail' else 0
    emit(kind='start', pid=os.getpid(), ppid=os.getppid(), exe=exe[8:] if exe.startswith('/private/') else exe,
         exe_sha256=digest, bench_env=False)
    emit(kind='begin', suite='SuiteA', test='testOne')
    emit(kind='result', suite='SuiteA', test='testOne', status='fail' if failures else 'pass', assertions=1, failures=failures)
    emit(kind='end', tests=1, assertions=1, failures=failures, verdict='FAIL' if failures else 'PASS')
if mode == 'mutate-tree':
    with open('T/SuiteA.swift', 'a') as f:
        f.write('// edited by the running test\\n')
if mode.startswith('evidence '):  # 'evidence NAME HOW': the tested process removes, replaces or locks a file of its own run
    _, name, how = mode.split(' ')
    target = os.path.join(os.path.dirname(os.environ['AIPET_TEST_RESULTS']), name)
    os.chmod(target, 0) if how == 'unreadable' else os.remove(target)
    if how == 'directory':
        os.mkdir(target)
if mode == 'plant-result':  # a result file that the gate did not write, planted where the gate is about to write its own
    with open(os.path.join(os.path.dirname(os.environ['AIPET_TEST_RESULTS']), 'GATE.json'), 'w') as f:
        json.dump({'candidate_scope': 'ACCEPTED', 'acceptance_verdict': 'PASS'}, f)
if mode == 'leftover':
    subprocess.Popen(['/bin/sleep', '30'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
sys.stderr.write('stand-in stderr\\n')
sys.stdout.buffer.write(('▸ SuiteA\\n' + ('  ✗ testOne — boom  (X.swift:1)\\n' if failures else '  ✓ testOne\\n') + '─' * 48 + '\\n' +
                         ('FAIL — 1 failure(s) across 1 assertions\\n' if failures else 'PASS — 1 assertions\\n')).encode())
sys.exit(failures)
""" % sys.executable


class Hermetic(unittest.TestCase):
    """One repository with a base commit and a candidate checkout, and stand-ins for the toolchain; everything else is the real pipeline."""

    MAIN = 'let a = SuiteA()\nrunSuite("SuiteA", [\n    ("testOne", a.testOne),\n])\n'

    def setUp(self):
        self.tmp = os.path.realpath(tempfile.mkdtemp())
        self.env = {'PATH': G.SAFE_PATH, 'HOME': self.tmp, 'GIT_CONFIG_NOSYSTEM': '1', 'GIT_DEFAULT_HASH': 'sha1', 'LANG': 'C',
                    'GIT_AUTHOR_NAME': 't', 'GIT_AUTHOR_EMAIL': 't@invalid', 'GIT_COMMITTER_NAME': 't',
                    'GIT_COMMITTER_EMAIL': 't@invalid'}
        self.cand, self.policy = os.path.join(self.tmp, 'cand'), os.path.join(self.tmp, 'policy.json')
        with open(os.path.join(HERE, 'aipet_gate.py'), 'rb') as f:
            gate = f.read()
        policy = {'schema': G.POLICY_SCHEMA, 'record_version': G.RECORD_VERSION, 'test_main': 'T/main.swift',
                  'test_sources': 'T', 'test_module': 'T', 'test_product': 'tbin', 'aux_products': [],
                  'runtime_bundles': [{'bundle': 'T.bundle', 'subdir': '', 'source': 'T/Res'}],
                  'build_inputs': ['Package.swift'],
                  'protected_paths': ['Scripts/verification/policy.json', 'T/Harness.swift'], 'conditional': [],
                  'timeout_seconds': 60, 'limits': LIMITS}
        for rel, data in (('Scripts/verification/aipet_gate.py', gate),
                          ('Scripts/verification/policy.json', json.dumps(policy, indent=1).encode()),
                          ('Package.swift', b'// package\n'), ('T/main.swift', self.MAIN.encode()),
                          ('T/Harness.swift', b'// harness\n'), ('T/Res/data.json', b'{}\n'),
                          ('T/SuiteA.swift', b'final class SuiteA { func testOne() {} }\n'),
                          ('.gitignore', b'.build/\n')):
            self.write(self.cand, rel, data)
        self.git('init', '-q')
        self.new_base()
        self.saved = {n: getattr(G, n) for n in ('resolve_tools', 'toolchain_identity', 'builder_cmd', 'binary_tests', 'git')}
        G.resolve_tools = lambda env: {'swift-demangle': '/usr/bin/true', 'nm': '/usr/bin/true'}
        G.toolchain_identity = lambda env: {}
        G.builder_cmd = lambda builder, extra: self.fail('this candidate must not be built')

    def tearDown(self):
        for n, f in self.saved.items():
            setattr(G, n, f)
        shutil.rmtree(self.tmp)

    def write(self, root, rel, data):
        p = os.path.join(root, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, 'wb') as f:
            f.write(data)

    def git(self, *args, cwd=None, env=None, data=None):
        return subprocess.run(['git', '-c', 'commit.gpgsign=false', '-c', 'core.ignorecase=false', '-c', 'protocol.file.allow=always', *args], cwd=cwd or self.cand,
                              env=env or self.env, input=data, check=True, capture_output=True).stdout.decode().strip()

    def commit(self):
        self.git('add', '-A')
        self.git('commit', '-q', '--allow-empty', '-m', 'x')
        return self.git('rev-parse', 'HEAD')

    def new_base(self, without=None):
        """Commits the candidate directory as it is as the trusted base, and copies its policy out as the job does. without: a path the base never had."""
        shutil.copy(os.path.join(self.cand, 'Scripts/verification/policy.json'), self.policy)
        if without:
            shutil.move(os.path.join(self.cand, without), os.path.join(self.tmp, 'aside'))
        self.base = self.commit()
        if without:
            shutil.move(os.path.join(self.tmp, 'aside'), os.path.join(self.cand, without))

    def fake_build(self, mode='pass', tests=('SuiteA.testOne',), script='true'):
        """Stand-in build: places the stand-in test binary and its resource bundle. script runs first."""
        tbin = os.path.join(self.tmp, 'tbin')
        with open(tbin, 'w', encoding='utf-8') as f:
            f.write(STAND_IN.replace("'MODE'", repr(mode)))
        os.chmod(tbin, 0o755)
        bin_dir = os.path.join(self.cand, '.build', 'debug')
        G.builder_cmd = lambda builder, extra: (['/bin/echo', bin_dir] if extra == ['--show-bin-path'] else [
            '/bin/sh', '-ec', f'{script}; /bin/mkdir -p "{bin_dir}"; /bin/cp "{tbin}" "{bin_dir}/tbin"; '
                              f'/bin/cp -R "{self.cand}/T/Res" "{bin_dir}/T.bundle"'])
        G.binary_tests = lambda binary, tools, module, env: set(tests)

    def run_gate(self, name='out', sub='run', *extra):
        """The real CLI path; returns (exit status, GATE.json, run-manifest.json, output directory)."""
        out = os.path.join(self.tmp, name)
        rc = G.main([sub, '--candidate', self.cand, '--base', self.base, '--trust-mode', 'base-controlled', '--policy', self.policy, '--label', 't',
                     '--out', out, '--work', os.path.join(self.tmp, name + '-work')] + list(extra))
        docs = []
        for n in ('GATE.json', 'run-manifest.json'):
            with open(os.path.join(out, n), encoding='utf-8') as f:
                docs.append(json.load(f))
        return rc, docs[0], docs[1], out


class Inspection(Hermetic):
    """V-G5: `revalidate` is a diagnostic. It never accepts, never exits 0, and names the exact inconsistency it found.
    Every case starts from a record that the real `run` path wrote."""

    def record(self, mode='pass', sub='run', *extra):
        self.commit()
        self.fake_build(mode)
        self.rc, self.g, self.m, self.dir = self.run_gate('rec', sub, *extra)

    def inspect(self, edit=None, files=None, rehash=True, raw=None, args=()):
        """Copies the record, lets edit(g, m) change both documents in place, rewrites them, and inspects the copy."""
        self.n = getattr(self, 'n', 0) + 1
        d = os.path.join(self.tmp, f'copy{self.n}')
        shutil.copytree(self.dir, d)
        g, m = json.loads(json.dumps(self.g)), json.loads(json.dumps(self.m))
        for name, data in (files or {}).items():
            if data is None:
                os.remove(os.path.join(d, name))
            else:
                with open(os.path.join(d, name), 'wb') as f:
                    f.write(data)
        if edit:
            edit(g, m)
            self.save(os.path.join(d, 'run-manifest.json'), m)
            if rehash:
                g['manifest_sha256'] = G.sha256_file(os.path.join(d, 'run-manifest.json'))
            self.save(os.path.join(d, 'GATE.json'), g)
        for name, change in (raw or {}).items():  # byte-level edits a JSON writer cannot produce
            with open(os.path.join(d, name), encoding='utf-8') as f:
                text = f.read()
            with open(os.path.join(d, name), 'w', encoding='utf-8') as f:
                f.write(change(text))
        out = os.path.join(self.tmp, f'inspect{self.n}')
        rc = G.main(['revalidate', '--run-dir', d, '--out', out] + list(args))
        with open(os.path.join(out, 'REVALIDATION.json'), encoding='utf-8') as f:
            rv = json.load(f)
        self.assertEqual(rv['acceptance_verdict'], 'NOT_ACCEPTANCE')  # for every record, good or bad
        self.assertIn(rc, (G.EXIT_NOT_ACCEPTED, G.EXIT_RECORD_CONSISTENT))
        self.assertEqual(rc == G.EXIT_RECORD_CONSISTENT, rv['diagnostic_outcome'] == 'CONSISTENT' and not args
                         and rv['original']['run_class'] == 'formal' and rv['original']['execution_verdict'] == 'PASS')
        self.assertNotIn('GATE_INTERNAL_ERROR', rv['findings'])
        return rv

    def save(self, path, doc):
        with open(path, 'w', encoding='utf-8') as f:
            json.dump(doc, f, indent=1, sort_keys=True, ensure_ascii=False)

    def expect(self, rv, outcome, *codes, detail=''):
        self.assertEqual(rv['diagnostic_outcome'], outcome, rv['findings'])
        for c in codes:
            self.assertIn(c, rv['findings'])
        if detail:
            self.assertTrue(any(detail in d for d in rv['findings'][codes[0]]['details']), rv['findings'][codes[0]])

    def test_a_control_file_longer_than_the_read_cap_is_invalid_not_read_as_its_prefix(self):
        self.record()
        saved = G.EVIDENCE_READ_CAP
        try:
            G.EVIDENCE_READ_CAP = max(os.path.getsize(os.path.join(self.dir, n)) for n in os.listdir(self.dir)) + 64
            for name in ('GATE.json', 'run-manifest.json'):
                # valid JSON, whitespace up to the cap, then garbage: the first cap + 1 bytes still parse
                pad = lambda text: text + ' ' * (G.EVIDENCE_READ_CAP + 1 - len(text.encode('utf-8'))) + 'GARBAGE'
                self.expect(self.inspect(raw={name: pad}), 'INCONSISTENT', 'ORIGINAL_EVIDENCE_INVALID', detail=name)
        finally:
            G.EVIDENCE_READ_CAP = saved

    def test_genuine_pass_record_is_consistent_and_still_not_acceptance(self):
        self.record()
        self.assertEqual((self.rc, self.g['acceptance_verdict'], self.g['candidate_scope']), (0, 'PASS', 'ACCEPTED'))
        self.assertEqual(set(self.m), G.MANIFEST_KEYS)
        self.assertEqual(set(self.g), G.GATE_KEYS)
        rv = self.inspect()
        self.expect(rv, 'CONSISTENT')
        self.assertEqual((rv['findings'], rv['original']['acceptance_verdict'], rv['rederived']['execution_verdict']), ({}, 'PASS', 'PASS'))
        self.assertIn('no trust anchor', ' '.join(rv['inspection_scope']['not_checked']))
        self.assertIn('containment', ' '.join(rv['inspection_scope']['checked']))

    def test_consistent_forgery_is_undetectable_and_never_accepted(self):
        self.record()
        new = G.sha256_bytes(b'replaced after the run\n')

        def edit(g, m):
            g['evidence']['stderr.txt'] = m['evidence']['stderr.txt'] = new
        rv = self.inspect(edit, files={'stderr.txt': b'replaced after the run\n'})
        self.expect(rv, 'CONSISTENT')  # hashes from one directory cannot authenticate that directory

    def test_non_pass_record_keeps_its_verdict_and_exit_status(self):
        for mode, verdict, code in (('fail', 'FAIL', 'REQUIRED_FAILED'), ('leftover', 'INCOMPLETE', 'LEFTOVER_PROCESSES')):
            with self.subTest(mode):
                self.record(mode)
                self.assertEqual((self.rc, self.g['execution_verdict']), (1, verdict))
                rv = self.inspect()
                self.expect(rv, 'CONSISTENT')  # the record is honest; inspect() already checked that the exit status is 1
                self.assertEqual((rv['original']['execution_verdict'], rv['rederived']['execution_verdict']), (verdict, verdict))
                self.assertIn(code, rv['rederived']['reasons'])
                shutil.rmtree(self.dir)
                shutil.rmtree(self.dir + '-work')
                shutil.rmtree(os.path.join(self.cand, '.build'))

    def test_schema_must_be_present_supported_and_unambiguous(self):
        self.record()

        def drop(g, m):
            del g['schema'], m['schema']

        def other(g, m):
            m['schema'] = 'aipet-gate-manifest/99'

        def old_gate(g, m):
            g['gate_version'] = m['gate_version'] = 'aipet-gate/2'

        def number(g, m):
            m['schema'] = 1

        def null(g, m):
            g['schema'] = None
        for edit in (drop, other, old_gate):
            self.expect(self.inspect(edit), 'NOT_ESTABLISHED', 'RECORD_SCHEMA_UNSUPPORTED')
        for edit in (number, null):
            self.expect(self.inspect(edit), 'INCONSISTENT', 'RECORD_SCHEMA_MALFORMED')
        dup = {'run-manifest.json': lambda s: s.replace('"schema":', '"schema": "aipet-gate-manifest/1", "schema":', 1)}
        self.expect(self.inspect(raw=dup), 'INCONSISTENT', 'ORIGINAL_EVIDENCE_INVALID', detail='RECORD_DUPLICATE_KEY')

    def test_legacy_record_cannot_prove_containment(self):
        self.record()
        for value in (True, False):
            def legacy(g, m):
                for doc in (g, m):
                    del doc['schema']
                    doc['gate_version'] = 'aipet-gate/2'
                del m['leftover_group_processes'], m['expectations']['leftover_group_processes'], m['exe_report']
                m['leftover_session_processes'] = value
            rv = self.inspect(legacy)
            self.expect(rv, 'NOT_ESTABLISHED', 'CONTAINMENT_UNVERIFIED', 'RECORD_SCHEMA_UNSUPPORTED',
                        detail=f'leftover_session_processes={value}')
            self.assertEqual(rv['original']['execution_verdict'], 'PASS')  # still readable, never consistent

    def test_containment_field_must_be_an_explicit_boolean(self):
        self.record()

        def missing(g, m):
            del m['leftover_group_processes'], m['expectations']['leftover_group_processes'], g['identity']['leftover_group_processes']
        self.expect(self.inspect(missing), 'INCONSISTENT', 'CONTAINMENT_UNVERIFIED', 'ORIGINAL_EVIDENCE_INVALID', 'REASONS_NOT_REPRODUCED')
        for value in (None, 0, 'false', [], {}):
            def edit(g, m):
                m['leftover_group_processes'] = m['expectations']['leftover_group_processes'] = value
                g['identity']['leftover_group_processes'] = value
            self.expect(self.inspect(edit), 'INCONSISTENT', 'CONTAINMENT_UNVERIFIED', 'REASONS_NOT_REPRODUCED')

        def disagree(g, m):
            m['expectations']['leftover_group_processes'] = True
        self.expect(self.inspect(disagree), 'INCONSISTENT', 'ORIGINAL_RECORDS_DISAGREE', detail='expectations.leftover_group_processes')

    def test_stripped_containment_failure_is_rederived(self):
        self.record('leftover')

        def strip(g, m):
            del g['reasons']['LEFTOVER_PROCESSES']
            g['execution_verdict'] = g['acceptance_verdict'] = 'PASS'
        self.expect(self.inspect(strip), 'INCONSISTENT', 'ORIGINAL_RECORDS_DISAGREE', detail='reasons')

        def strip_both(g, m):
            strip(g, m)
            del m['reasons']['LEFTOVER_PROCESSES']
            m['execution_verdict'], m['rederivable_reasons'] = 'PASS', []
        rv = self.inspect(strip_both)
        self.expect(rv, 'INCONSISTENT', 'REASONS_NOT_REPRODUCED', detail='LEFTOVER_PROCESSES')
        self.assertEqual(sorted(rv['findings']), ['REASONS_NOT_REPRODUCED'])

    def test_recorded_drift_cannot_be_hidden(self):
        self.record()
        for key, code in (('bundles_post', 'RESOURCE_DRIFT'), ('binaries_post', 'BINARY_CHANGED_DURING_RUN')):
            def drift(g, m, hide_in_manifest=True):
                name = sorted(m[key])[0]
                m[key][name] = g['identity'][key][name] = 'd' * 64
                if not hide_in_manifest:
                    m['reasons'][code] = {'state': 'INVALID', 'details': ['x']}
                    m['execution_verdict'], m['rederivable_reasons'] = 'INVALID', sorted(m['rederivable_reasons'] + [code])
            rv = self.inspect(drift)  # both documents claim PASS; the identities still show the drift
            self.expect(rv, 'INCONSISTENT', 'REASONS_NOT_REPRODUCED', detail=code)
            rv = self.inspect(lambda g, m: drift(g, m, False))  # only GATE.json was edited to claim PASS
            self.expect(rv, 'INCONSISTENT', 'ORIGINAL_RECORDS_DISAGREE', detail='execution_verdict')

    def test_evidence_inventory_and_bytes(self):
        self.record()
        self.expect(self.inspect(files={'stdout.txt': b'x\n'}), 'INCONSISTENT', 'EVIDENCE_HASH_MISMATCH', detail='stdout.txt')
        for n in G.MANDATORY_EVIDENCE:
            self.expect(self.inspect(files={n: None}), 'INCONSISTENT', 'EVIDENCE_MISSING', 'EVIDENCE_HASH_MISMATCH', detail=n)
        new = G.sha256_bytes(b'replaced\n')

        def gate_only(g, m):
            g['evidence']['stderr.txt'] = new
        rv = self.inspect(gate_only, files={'stderr.txt': b'replaced\n'})
        self.expect(rv, 'INCONSISTENT', 'EVIDENCE_HASH_MISMATCH', 'ORIGINAL_RECORDS_DISAGREE', detail='run-manifest.json')
        for change in (lambda ev: ev.pop('stderr.txt'), lambda ev: ev.update({'extra.txt': 'e' * 64}), lambda ev: ev.update({'stderr.txt': 5}),
                       lambda ev: ev.update({'stderr.txt': 'E' * 64})):
            def edit(g, m):
                change(g['evidence'])
                change(m['evidence'])
            self.expect(self.inspect(edit), 'INCONSISTENT', 'EVIDENCE_INVENTORY_INVALID')
        self.expect(self.inspect(lambda g, m: m.update(finished_at='x'), rehash=False), 'INCONSISTENT', 'EVIDENCE_HASH_MISMATCH',
                    detail='run-manifest.json')

    def test_reason_and_verdict_records(self):
        self.record()
        for change, code, detail in (
                (lambda d: d.pop('reasons'), 'REASON_RECORD_INVALID', 'reasons is NoneType'),
                (lambda d: d.update(reasons=[]), 'REASON_RECORD_INVALID', 'reasons is list'),
                (lambda d: d.update(execution_verdict='INFO'), 'VERDICT_RECORD_INCONSISTENT', "execution_verdict='INFO'"),
                (lambda d: d['reasons'].update(TIMEOUT={'state': 'INFO', 'details': ['x']}), 'REASON_RECORD_INVALID', 'TIMEOUT'),
                (lambda d: d['reasons'].update(TIMEOUT={'state': 'INCOMPLETE', 'details': []}), 'REASON_RECORD_INVALID', 'TIMEOUT'),
                (lambda d: d['reasons'].update(TIMEOUT={'state': 'INCOMPLETE', 'details': ['x']}), 'VERDICT_RECORD_INCONSISTENT', 'imply INCOMPLETE')):
            def edit(g, m):
                change(g)
                change(m)
            self.expect(self.inspect(edit), 'INCONSISTENT', code, detail=detail)
        self.expect(self.inspect(lambda g, m: g.update(acceptance_verdict='OWNER_ACCEPTANCE_REQUIRED')), 'INCONSISTENT',
                    'VERDICT_RECORD_INCONSISTENT', detail='acceptance_verdict')

    def test_unknown_reason_code_is_named(self):
        self.record()

        def edit(g, m):
            for d in (g, m):
                d['reasons']['SOME_NEW_ERROR'] = {'state': 'INVALID', 'details': ['x']}
                d['execution_verdict'] = 'INVALID'
            g['acceptance_verdict'] = 'INVALID'
        rv = self.inspect(edit)  # the two records agree and are honest about the verdict: the unknown code is the only finding
        self.expect(rv, 'INCONSISTENT', 'UNKNOWN_REASON_CODE', detail='SOME_NEW_ERROR')
        self.assertEqual(sorted(rv['findings']), ['UNKNOWN_REASON_CODE'])

    def test_identity_records_must_agree(self):
        self.record()
        for k, v in (('candidate_tree', 'f' * 40), ('exit_code', 1), ('timed_out', 0), ('gate_sha256', 'e' * 64), ('python', {})):
            self.expect(self.inspect(lambda g, m: g['identity'].update({k: v})), 'INCONSISTENT', 'ORIGINAL_RECORDS_DISAGREE',
                        detail=f'identity.{k}')
        self.expect(self.inspect(lambda g, m: g['counts'].update(required_pass=2)), 'INCONSISTENT', 'REASONS_NOT_REPRODUCED', detail='counts')
        self.expect(self.inspect(lambda g, m: m.update(surprise=1)), 'INCONSISTENT', 'ORIGINAL_EVIDENCE_INVALID', detail="unexpected keys ['surprise']")
        self.expect(self.inspect(lambda g, m: m['expectations'].update(nonce='0' * 32)), 'INCONSISTENT', 'ORIGINAL_RECORDS_DISAGREE',
                    detail='expectations.nonce')

        def scope(g, m):
            g['candidate_scope'] = m['candidate_scope'] = 'REJECTED_BEFORE_BUILD'
        self.expect(self.inspect(scope), 'INCONSISTENT', 'ORIGINAL_RECORDS_DISAGREE', detail='candidate_scope does not follow')

    def test_executable_identity_is_replayed_not_resolved_here(self):
        self.record()
        rep = self.m['exe_report']
        self.assertEqual(rep['resolved'], self.m['executable'])
        shutil.rmtree(os.path.join(self.cand, '.build'))  # the executable no longer exists on the inspecting host
        real = os.path.realpath
        os.path.realpath = lambda p, **kw: '/decoy' if 'tbin' in str(p) else real(p, **kw)
        try:
            self.expect(self.inspect(), 'CONSISTENT')
        finally:
            os.path.realpath = real

        def other_file(g, m):
            m['exe_report'] = g['identity']['exe_report'] = {'reported': rep['reported'], 'resolved': '/opt/other/tbin'}
        self.expect(self.inspect(other_file), 'INCONSISTENT', 'REASONS_NOT_REPRODUCED', detail='EXE_PATH_MISMATCH')

        def other_report(g, m):
            m['exe_report'] = g['identity']['exe_report'] = {'reported': '/opt/other/tbin', 'resolved': rep['resolved']}
        self.expect(self.inspect(other_report), 'INCONSISTENT', 'REASONS_NOT_REPRODUCED')

        def unrecorded(g, m):
            m['exe_report'] = g['identity']['exe_report'] = None
        self.expect(self.inspect(unrecorded), 'INCONSISTENT', 'REASONS_NOT_REPRODUCED', detail='EXE_RESOLUTION_UNRECORDED')

    def test_malformed_records_are_classified_not_crashes(self):
        self.record()
        for change in (lambda g, m: m.update(inventory={'registered': 5, 'required': [], 'conditional': []}), lambda g, m: m.update(inventory=[]),
                       lambda g, m: m['inventory'].update(required=[]), lambda g, m: m.update(expectations=['x']),
                       lambda g, m: m['expectations'].update(child_pid=True), lambda g, m: m['expectations'].update(limits={}),
                       lambda g, m: m.update(trust_mode=['x']), lambda g, m: m.update(run_class=None), lambda g, m: m.update(binaries_pre='x'),
                       lambda g, m: m.update(bundles_post={}), lambda g, m: g.update(identity=[]), lambda g, m: g.update(evidence=None),
                       lambda g, m: g.update(execution_verdict=['PASS']), lambda g, m: m.update(candidate_unchanged=1),
                       lambda g, m: m.update(executable=5)):
            self.expect(self.inspect(change), 'INCONSISTENT')
        for name in ('GATE.json', 'run-manifest.json'):
            for data in (b'[1]', b'', b'{"a":', b'\xff', None):
                self.expect(self.inspect(files={name: data}), 'INCONSISTENT', 'ORIGINAL_EVIDENCE_INVALID', detail=name)

    def test_each_input_is_read_once(self):
        self.record()
        opens, real_open = [], open

        def counting_open(p, mode='r', *args, **kw):
            if 'r' in mode and os.path.dirname(str(p)).startswith(os.path.join(self.tmp, 'copy')):
                opens.append(os.path.basename(str(p)))
            return real_open(p, mode, *args, **kw)
        G.open = counting_open
        try:
            self.expect(self.inspect(), 'CONSISTENT')
        finally:
            del G.open
        self.assertEqual(sorted(opens), sorted(('GATE.json', 'run-manifest.json') + G.MANDATORY_EVIDENCE))

    def test_research_copies_and_negative_controls_are_never_more_than_research(self):
        self.record()
        with open(os.path.join(self.dir, 'results.jsonl'), 'rb') as f:
            ledger = f.read()
        copy = os.path.join(self.tmp, 'ledger.jsonl')
        for data, outcome in ((ledger, 'CONSISTENT'), (ledger.replace(b'"assertions": 1, "failures": 0, "kind": "result"',
                                                                      b'"assertions": 2, "failures": 0, "kind": "result"'), 'INCONSISTENT')):
            with open(copy, 'wb') as f:
                f.write(data)
            rv = self.inspect(args=['--research-control', '--results', copy])
            self.expect(rv, outcome)
            self.assertEqual((rv['run_class'], rv['substituted_inputs']), ('research-inspection', ['results.jsonl']))
            self.assertIn('results.jsonl: replaced for this inspection', ' '.join(rv['inspection_scope']['not_checked']))
        with self.assertRaises(SystemExit):
            G.main(['revalidate', '--run-dir', self.dir, '--out', self.tmp + '/x', '--results', copy])

    def facts(self, scope=None, **kw):
        """An edit that states other facts in every place that repeats them, so the two records still agree with each other."""
        def edit(g, m):
            for k, v in kw.items():
                for doc in (m, g['identity'], m['expectations']):
                    if k in doc:
                        doc[k] = v
            if scope:
                g['candidate_scope'] = m['candidate_scope'] = scope
        return edit

    def reasons(self, code, verdict, details=('x',), drop=False):
        """An edit that adds (or drops) one reason in both records, with verdicts that honestly follow from the result."""
        def edit(g, m):
            for d in (g, m):
                if drop:
                    del d['reasons'][code]
                else:
                    d['reasons'][code] = {'state': G.REASON_STATE[code], 'details': list(details)}
                d['execution_verdict'] = verdict
            g['acceptance_verdict'] = G.acceptance_for(m['trust_mode'], verdict)
        return edit

    def only(self, rv, outcome, code, detail):
        self.expect(rv, outcome, code, detail=detail)
        self.assertEqual(sorted(rv['findings']), [code])

    def test_recorded_mutation_cannot_carry_a_pass(self):
        self.record()  # the exact contradiction: the tree changed, the scope says so, and the verdict is still PASS
        self.only(self.inspect(self.facts('REJECTED_AFTER_EXECUTION', candidate_unchanged=False)), 'INCONSISTENT', 'REASONS_NOT_REPRODUCED',
                  "not recorded at all ['CANDIDATE_MUTATED']")
        shutil.rmtree(self.dir), shutil.rmtree(self.dir + '-work'), shutil.rmtree(os.path.join(self.cand, '.build'))
        self.record('mutate-tree')
        rv = self.inspect()  # the honest record of the same event
        self.expect(rv, 'CONSISTENT')
        self.assertEqual((rv['original']['execution_verdict'], rv['rederived']['execution_verdict'], rv['reason_basis']),
                         ('INVALID', 'INVALID', {'evidence': [], 'recorded_facts': ['CANDIDATE_MUTATED'], 'unconfirmed_claims': []}))
        self.only(self.inspect(self.reasons('CANDIDATE_MUTATED', 'PASS', drop=True)), 'INCONSISTENT', 'REASONS_NOT_REPRODUCED', 'CANDIDATE_MUTATED')
        self.only(self.inspect(self.reasons('CANDIDATE_MUTATED', 'INVALID', ['only a comment changed'])), 'INCONSISTENT', 'REASONS_NOT_REPRODUCED',
                  'CANDIDATE_MUTATED: the recorded details')

    def test_facts_an_executed_run_cannot_have(self):
        self.record()
        for edit, detail in (
                (self.facts('UNDETERMINED', build_executed=False), 'build_executed=False'), (self.facts(build_exit=1), 'build_exit=1'),
                (self.facts(build_exit=None), 'build_exit=None'), (self.facts(build_exit=False), 'build_exit=False'),
                (self.facts(bin_dir='/opt/elsewhere'), 'build directory'), (self.facts(discovery={'binary_tests': 2, 'source_test_decls': 1}), 'discovery='),
                (self.facts(discovery={'binary_tests': 5, 'source_test_decls': 5}), 'with 1 registered tests'), (self.facts(discovery=None), 'discovery=None')):
            self.only(self.inspect(edit), 'INCONSISTENT', 'RECORDED_FACTS_CONTRADICT', detail)

        def other_ref(g, m):
            g['trust_mode'] = m['trust_mode'] = 'trusted-ref'
        self.only(self.inspect(other_ref), 'INCONSISTENT', 'RECORDED_FACTS_CONTRADICT', 'trusted-ref')
        for edit in (self.facts(timed_out=True), self.facts(exit_code=None)):  # a run has an exit status or a timeout, never both or neither
            self.expect(self.inspect(edit), 'INCONSISTENT', 'RECORDED_FACTS_CONTRADICT', 'REASONS_NOT_REPRODUCED', detail='timed_out=')
        for edit in (self.facts(candidate_head='main'), self.facts(candidate_tree=''), self.facts(policy_sha256='x'), self.facts(gate_sha256=None)):
            self.expect(self.inspect(edit), 'INCONSISTENT', 'ORIGINAL_EVIDENCE_INVALID', detail='is not an object id or hash')

    def test_reasons_without_support_are_rejected(self):
        self.record()
        for code, verdict in (('CONDITIONAL_EXECUTED', 'PASS'), ('CONDITIONAL_SKIPPED', 'PASS'), ('REQUIRED_FAILED', 'FAIL'), ('TIMEOUT', 'INCOMPLETE'),
                              ('CANDIDATE_MUTATED', 'INVALID'), ('BUILD_FAILED', 'INVALID'), ('PROTECTED_PATH_CHANGED', 'INCOMPLETE'),
                              ('EVIDENCE_MISSING', 'INCOMPLETE'), ('BOOTSTRAP_SELF_INTRODUCED_GATE', 'PASS'), ('BOOTSTRAP_PROTECTED_PATHS', 'PASS')):
            self.only(self.inspect(self.reasons(code, verdict)), 'INCONSISTENT', 'REASONS_NOT_REPRODUCED', f"recorded without support ['{code}']")
        error = self.reasons('GATE_INTERNAL_ERROR', 'INVALID')
        self.only(self.inspect(error), 'INCONSISTENT', 'ORIGINAL_RECORDS_DISAGREE', 'candidate_scope does not follow')  # it cannot leave the scope accepted
        rv = self.inspect(lambda g, m: (error(g, m), self.facts('UNDETERMINED')(g, m)))  # nothing can confirm or refute it: reported as a claim
        self.expect(rv, 'CONSISTENT')
        self.assertEqual(rv['reason_basis'], {'evidence': [], 'recorded_facts': [], 'unconfirmed_claims': ['GATE_INTERNAL_ERROR']})

    def test_required_reasons_and_their_details_are_rederived(self):
        self.record('fail')
        self.assertEqual(self.inspect()['reason_basis']['evidence'], ['REQUIRED_FAILED'])
        self.expect(self.inspect(self.reasons('REQUIRED_FAILED', 'PASS', drop=True)), 'INCONSISTENT', 'REASONS_NOT_REPRODUCED',
                    detail="not recorded at all ['REQUIRED_FAILED']")
        self.only(self.inspect(self.reasons('REQUIRED_FAILED', 'FAIL', ['SuiteA.testOther failures=1'])), 'INCONSISTENT', 'REASONS_NOT_REPRODUCED',
                  'REQUIRED_FAILED: the recorded details')

    def test_bootstrap_record_is_consistent_and_must_name_its_mode(self):
        self.new_base(without='Scripts')
        self.record('pass', 'run', '--trust-mode', 'bootstrap')
        self.assertEqual((self.rc, self.g['acceptance_verdict'], self.g['candidate_scope']), (3, 'OWNER_ACCEPTANCE_REQUIRED', 'ACCEPTED'))
        rv = self.inspect()
        self.expect(rv, 'CONSISTENT')
        self.assertEqual(rv['reason_basis'], {'evidence': [], 'recorded_facts': ['BOOTSTRAP_SELF_INTRODUCED_GATE'],
                                              'unconfirmed_claims': ['BOOTSTRAP_PROTECTED_PATHS']})
        self.only(self.inspect(self.reasons('BOOTSTRAP_SELF_INTRODUCED_GATE', 'PASS', drop=True)), 'INCONSISTENT', 'REASONS_NOT_REPRODUCED',
                  'BOOTSTRAP_SELF_INTRODUCED_GATE')
        self.only(self.inspect(self.reasons('BOOTSTRAP_SELF_INTRODUCED_GATE', 'PASS', ['approved by the owner'])), 'INCONSISTENT',
                  'REASONS_NOT_REPRODUCED', 'BOOTSTRAP_SELF_INTRODUCED_GATE: the recorded details')

    def test_every_recorded_value_is_checked_or_listed_as_never_checked(self):
        """Changes each manifest value alone, in every place that repeats it. What stays CONSISTENT must be on the printed not_checked list."""
        self.record()

        def other(v):
            if type(v) is bool:
                return not v
            if isinstance(v, int):
                return v + 1
            if isinstance(v, str):
                return ('1' if v[:1] == '0' else '0') + v[1:] if re.fullmatch('[0-9a-f]{32,64}', v) else v + 'x'
            return 'x'

        def leaves(o, path=()):
            if not (isinstance(o, (dict, list)) and o):
                return [path]
            return [x for k, v in (o.items() if isinstance(o, dict) else enumerate(o)) for x in leaves(v, path + (k,))]
        silent = set()
        for path in leaves(self.m):
            def edit(g, m):
                top = path[0]
                copies = [m] + [g] * (top in G.SHARED_KEYS) + [g['identity']] * (top in G.IDENTITY_KEYS) + [m['expectations']] * (top in G.EXPECTATION_KEYS)
                for doc in copies:
                    for k in path[:-1]:
                        doc = doc[k]
                    doc[path[-1]] = other(doc[path[-1]])
                m['expectations']['exe_realpath'] = m['executable'] if top == 'executable' else m['expectations']['exe_realpath']
            if self.inspect(edit)['diagnostic_outcome'] == 'CONSISTENT':
                silent.add('.'.join(path[:2]) if path[0] in ('expectations', 'inventory') else path[0])
        said = {'expectations.limits': 'limits', 'build_log_sha256': 'build.log', 'started_at': 'times', 'finished_at': 'times',
                'cwd': 'paths', 'gate_path': 'paths', 'policy_path': 'paths'}
        self.assertEqual(silent, set(said) | {'candidate_head', 'candidate_tree', 'base_commit', 'base_tree', 'gate_sha256', 'policy_sha256', 'label', 'builder', 'env_keys',
                                              'tools', 'toolchain', 'python', 'timeout_s', 'inventory.base_registered'})
        listed = ' '.join(G.NOT_CHECKED)
        self.assertEqual([s for s in sorted(silent) if not re.search(r'(?<![\w.])' + re.escape(said.get(s, s)) + r'(?![\w.]*\w)', listed)], [])

    def test_only_the_steps_that_ran_are_reported(self):
        self.record()
        steps = {k: v for k, v in G.STEPS.items()}

        def scope(rv, *not_run):
            s = rv['inspection_scope']
            self.assertEqual(s['not_run'], [v for k, v in steps.items() if k in not_run])
            self.assertEqual(s['checked'], [v for k, v in steps.items() if k not in not_run])
        scope(self.inspect())
        scope(self.inspect(self.facts(policy_sha256='x')), 'drift', 'ledger', 'reasons')

        def unsupported(g, m):
            g['gate_version'] = m['gate_version'] = 'aipet-gate/3'
        scope(self.inspect(unsupported), 'pair', 'keys', 'facts', 'drift', 'reasons')
        scope(self.inspect(files={'GATE.json': b'{'}), *steps)

    def test_negative_control_result_must_follow_from_its_record(self):
        self.record('pass', 'nc-run', '--expect', 'NONCE_MISMATCH', '--nc-override-nonce', 'f' * 32)
        for change in ({'nc_result': 'NOT_REJECTED'}, {'nc_missing_expected': ['X']}, {'nc_expected': ['TIMEOUT']}, {'nc_expected': None},
                       {'nc_expected_failed_tests': [1]}):
            self.only(self.inspect(lambda g, m: g.update(change)), 'INCONSISTENT', 'VERDICT_RECORD_INCONSISTENT', 'nc_result=')

    def test_negative_control_relabelled_formal_is_inconsistent(self):
        self.record('pass', 'nc-run', '--expect', 'NONCE_MISMATCH', '--nc-override-nonce', 'f' * 32)
        self.assertEqual((self.rc, self.g['nc_result']), (G.EXIT_NC_REJECTED, 'REJECTED_AS_EXPECTED'))
        self.expect(self.inspect(), 'CONSISTENT')

        def relabel(g, m):
            g['run_class'] = m['run_class'] = 'formal'
        self.expect(self.inspect(relabel), 'INCONSISTENT', 'ORIGINAL_EVIDENCE_INVALID', detail='nc_options')

    def test_run_that_never_executed_has_nothing_to_inspect(self):
        self.write(self.cand, 'Package.swift', b'// changed\n')
        self.commit()
        self.rc, self.g, self.m, self.dir = self.run_gate('rec')
        rv = self.inspect()
        self.only(rv, 'NOT_ESTABLISHED', 'NO_EXECUTION_EVIDENCE', 'executed=False')
        self.assertEqual(rv['inspection_scope']['checked'], [G.STEPS[k] for k in ('schema', 'pair', 'facts')])  # no evidence was inspected
        self.assertEqual(rv['reason_basis'], {'evidence': [], 'recorded_facts': [], 'unconfirmed_claims': ['BUILD_INPUT_CHANGED']})

        def claims_pass(g, m):
            for d in (g, m):
                d.update(reasons={}, execution_verdict='PASS', candidate_scope='UNDETERMINED')
            g['acceptance_verdict'] = 'PASS'
        for edit, detail in ((claims_pass, 'no recorded reason ends a run before the build'),
                             (self.reasons('REQUIRED_FAILED', 'FAIL'), "['REQUIRED_FAILED'] cannot come from"),
                             (self.reasons('BUILD_FAILED', 'INVALID'), "['BUILD_FAILED'] cannot come from")):
            self.expect(self.inspect(edit), 'INCONSISTENT', 'RECORDED_FACTS_CONTRADICT', 'NO_EXECUTION_EVIDENCE', detail=detail)

    def test_run_that_stopped_after_the_build_has_nothing_to_inspect(self):
        self.commit()
        self.fake_build(script='exit 1')
        self.rc, self.g, self.m, self.dir = self.run_gate('rec')
        self.only(self.inspect(), 'NOT_ESTABLISHED', 'NO_EXECUTION_EVIDENCE', 'executed=False')
        self.expect(self.inspect(self.reasons('BUILD_INPUT_CHANGED', 'INVALID')), 'INCONSISTENT', 'RECORDED_FACTS_CONTRADICT',
                    detail="['BUILD_INPUT_CHANGED'] cannot come from a run that ended after the build started")


class NegativeControlSeparation(unittest.TestCase):
    """V-G11."""

    def test_formal_run_has_no_nc_options(self):
        base = ['run', '--candidate', 'c', '--base', 'b', '--policy', 'p', '--trust-mode', 'bootstrap',
                '--out', 'o', '--work', 'w']
        for opt in (['--nc-substitute-binary', 'x'], ['--nc-override-nonce', 'x'], ['--nc-inject-env', 'A=1'],
                    ['--nc-preexisting-results', 'x'], ['--nc-allow-existing-build'], ['--nc-timeout', '1'],
                    ['--nc-mutate-resource-after-exit', 'x'], ['--expect', 'X']):
            with self.assertRaises(SystemExit, msg=opt):
                G.main(base + opt)

    def test_nc_result_semantics(self):
        self.assertEqual(G.nc_result_of({}, ['NONCE_MISMATCH'], [])[0], 'NOT_REJECTED')
        self.assertEqual(G.nc_result_of({'CONDITIONAL_SKIPPED': ['x']}, ['NONCE_MISMATCH'], [])[0], 'NOT_REJECTED')
        self.assertEqual(G.nc_result_of({'BUILD_FAILED': ['x']}, ['NONCE_MISMATCH'], [])[0], 'MECHANISM_NOT_DEMONSTRATED')
        self.assertEqual(G.nc_result_of({'NONCE_MISMATCH': ['x']}, ['NONCE_MISMATCH'], [])[0], 'REJECTED_AS_EXPECTED')
        self.assertEqual(G.nc_result_of({'NONCE_MISMATCH': ['x']}, [], [])[0], 'MECHANISM_NOT_DEMONSTRATED')
        r = {'REQUIRED_FAILED': ['S.testA failures=1']}
        self.assertEqual(G.nc_result_of(r, ['REQUIRED_FAILED'], ['S.testA'])[0], 'REJECTED_AS_EXPECTED')
        self.assertEqual(G.nc_result_of(r, ['REQUIRED_FAILED'], ['S.testB'])[0], 'MECHANISM_NOT_DEMONSTRATED')
        self.assertEqual(G.nc_result_of(dict(r, GATE_INTERNAL_ERROR=['tb']), ['REQUIRED_FAILED'], [])[0],
                         'MECHANISM_NOT_DEMONSTRATED')

    def test_acceptance_mapping(self):
        self.assertEqual(G.acceptance_for('bootstrap', 'PASS'), 'OWNER_ACCEPTANCE_REQUIRED')
        self.assertEqual(G.acceptance_for('base-controlled', 'PASS'), 'PASS')
        self.assertEqual(G.acceptance_for('trusted-ref', 'PASS'), 'PASS')
        self.assertEqual(G.acceptance_for('bootstrap', 'FAIL'), 'FAIL')
        self.assertEqual(G.acceptance_for('some-new-mode', 'PASS'), 'INVALID')


class RuntimeResources(unittest.TestCase):
    """V-G6: the runtime bundle must equal its source before execution (pre-run drift)."""

    def test_bundle_source_comparison(self):
        d = tempfile.mkdtemp()
        try:
            cand, bin_dir = os.path.join(d, 'cand'), os.path.join(d, 'bin')
            os.makedirs(os.path.join(cand, 'src', 'Fixtures'))
            os.makedirs(os.path.join(bin_dir, 'T.bundle', 'Fixtures'))
            for root in (os.path.join(cand, 'src', 'Fixtures'), os.path.join(bin_dir, 'T.bundle', 'Fixtures')):
                with open(os.path.join(root, 'a.json'), 'w') as f:
                    f.write('{"a":1}')
            policy = {'runtime_bundles': [{'bundle': 'T.bundle', 'subdir': 'Fixtures', 'source': 'src/Fixtures'}]}
            r = {}
            G.check_bundles_match_sources(cand, bin_dir, policy, r)
            self.assertEqual(r, {})
            with open(os.path.join(bin_dir, 'T.bundle', 'Fixtures', 'a.json'), 'w') as f:
                f.write('{"a":2}')
            G.check_bundles_match_sources(cand, bin_dir, policy, r)
            self.assertIn('RESOURCE_SOURCE_MISMATCH', r)
            r = {}
            os.remove(os.path.join(bin_dir, 'T.bundle', 'Fixtures', 'a.json'))
            G.check_bundles_match_sources(cand, bin_dir, policy, r)
            self.assertIn('RESOURCE_SOURCE_MISMATCH', r)
            before = G.bundle_identity(bin_dir, policy)
            with open(os.path.join(bin_dir, 'T.bundle', 'Fixtures', 'b.json'), 'w') as f:
                f.write('{}')
            self.assertNotEqual(before, G.bundle_identity(bin_dir, policy))  # post-run drift is visible
        finally:
            shutil.rmtree(d)


class ToolDiscovery(unittest.TestCase):
    """V-G8: a discovery failure is classified, never a silent skip."""

    def test_missing_xcrun_is_classified(self):
        with self.assertRaises(G.GateError) as cm:
            G.resolve_tools({'PATH': '/nonexistent'})
        self.assertEqual(cm.exception.code, 'TOOL_DISCOVERY_FAILED')

    @unittest.skipUnless(shutil.which('xcrun', path=G.SAFE_PATH), 'requires a macOS toolchain')
    def test_selected_toolchain_resolves(self):
        tools = G.resolve_tools({'PATH': G.SAFE_PATH, 'HOME': tempfile.gettempdir()})
        self.assertTrue(all(os.path.isfile(p) for p in tools.values()))


class ExitStatus(unittest.TestCase):
    """§4.5: exit 0 means formal acceptance and nothing else, so neither bootstrap self-certification, a fired
    negative control nor a consistent old record can turn a check green."""

    def test_mapping(self):
        self.assertEqual(G.exit_status('PASS'), 0)
        self.assertEqual(G.exit_status('OWNER_ACCEPTANCE_REQUIRED'), 3)
        for v in ('INCOMPLETE', 'FAIL', 'INVALID', 'NOT_ACCEPTANCE', 'CONSISTENT', 'unexpected'):
            self.assertEqual(G.exit_status(v), 1, v)
        codes = (G.EXIT_ACCEPTED, G.EXIT_NOT_ACCEPTED, G.EXIT_OWNER_DECISION, G.EXIT_RECORD_CONSISTENT, G.EXIT_NC_REJECTED)
        self.assertEqual(codes, (0, 1, 3, 4, 5))  # 2 is argparse's usage error

    def run_with(self, trust_mode, codes, sub='run', *extra):
        d = tempfile.mkdtemp()
        real = G.pipeline

        def fake_pipeline(a, run_class, nc, m, reasons, stats):
            for c in codes:
                G.add(reasons, c, 'synthetic')

        G.pipeline = fake_pipeline
        try:
            rc = G.main([sub, '--candidate', d, '--base', '0' * 40, '--policy', 'p', '--trust-mode', trust_mode,
                         '--out', os.path.join(d, 'out'), '--work', os.path.join(d, 'work')] + list(extra))
            with open(os.path.join(d, 'out', 'GATE.json')) as f:
                return rc, json.load(f)
        finally:
            G.pipeline = real
            shutil.rmtree(d)

    def test_run_exit_follows_acceptance(self):
        rc, g = self.run_with('bootstrap', ['BOOTSTRAP_SELF_INTRODUCED_GATE'])
        self.assertEqual((g['execution_verdict'], g['acceptance_verdict'], rc), ('PASS', 'OWNER_ACCEPTANCE_REQUIRED', 3))
        rc, g = self.run_with('base-controlled', [])
        self.assertEqual((g['acceptance_verdict'], rc), ('PASS', 0))
        rc, g = self.run_with('base-controlled', ['REQUIRED_FAILED'])
        self.assertEqual((g['acceptance_verdict'], rc), ('FAIL', 1))
        rc, g = self.run_with('bootstrap', ['REQUIRED_SKIPPED'])
        self.assertEqual((g['acceptance_verdict'], rc), ('INCOMPLETE', 1))

    def test_nc_run_never_exits_0(self):
        rc, g = self.run_with('base-controlled', ['NONCE_MISMATCH'], 'nc-run', '--expect', 'NONCE_MISMATCH')
        self.assertEqual((g['nc_result'], g['acceptance_verdict'], rc), ('REJECTED_AS_EXPECTED', 'NOT_ACCEPTANCE', 5))
        rc, g = self.run_with('base-controlled', [], 'nc-run', '--expect', 'NONCE_MISMATCH')
        self.assertEqual((g['nc_result'], g['acceptance_verdict'], rc), ('NOT_REJECTED', 'NOT_ACCEPTANCE', 1))


class Containment(unittest.TestCase):
    """V-G5: a process left behind in the test binary's process group is a failed containment condition, never PASS."""

    def test_leftover_group_process_is_detected_and_classified(self):
        d = tempfile.mkdtemp()
        try:
            script = os.path.join(d, 'leave.sh')
            with open(script, 'w') as f:
                f.write('#!/bin/sh\n/bin/sleep 30 &\nexit 0\n')
            os.chmod(script, 0o755)
            pid, rc, timed_out, leftover = G.execute(script, d, {'PATH': '/usr/bin:/bin'}, 30,
                                                     os.path.join(d, 'o'), os.path.join(d, 'e'))
            self.assertEqual((rc, timed_out, leftover), (0, False, True))
        finally:
            shutil.rmtree(d)
        lines, out, x = make_run()
        for value, code in ((True, 'LEFTOVER_PROCESSES'), (None, 'CONTAINMENT_UNVERIFIED'),
                            ('yes', 'CONTAINMENT_UNVERIFIED')):
            v, r = evaluate(seal(lines), out, x, leftover_group_processes=value)
            self.assertEqual((v, code in r), ('INCOMPLETE', True), value)
        self.assertEqual(evaluate(seal(lines), out, x, leftover_group_processes=False)[0], 'PASS')
        e, r = exp(x), {}
        del e['leftover_group_processes']  # a caller that records nothing about containment has not proven it
        G.validate_evidence(('\n'.join(seal(lines)) + '\n').encode(), ('\n'.join(out) + '\n').encode(), e, r)
        self.assertIn('CONTAINMENT_UNVERIFIED', r)


class RecordSize(Hermetic):
    """A run-manifest.json that `revalidate` could not read whole is never a passing record. Small policy limits let the cap sit
    below the size of a real record without making the policy invalid."""

    SMALL = {'max_record_bytes': 1024, 'max_results_bytes': 2048, 'max_stdout_bytes': 2048}

    def setUp(self):
        global LIMITS
        saved, LIMITS = LIMITS, self.SMALL
        try:
            super().setUp()
        finally:
            LIMITS = saved
        self.saved_cap = G.EVIDENCE_READ_CAP
        self.commit()
        self.fake_build()

    def tearDown(self):
        G.EVIDENCE_READ_CAP = self.saved_cap
        super().tearDown()

    def test_a_record_within_the_cap_passes(self):
        G.EVIDENCE_READ_CAP = 1 << 20
        rc, g, m, out = self.run_gate()
        self.assertEqual((rc, g['execution_verdict'], g['acceptance_verdict']), (0, 'PASS', 'PASS'), m['reasons'])
        self.assertLessEqual(os.path.getsize(os.path.join(out, 'run-manifest.json')), G.EVIDENCE_READ_CAP)

    def test_a_record_longer_than_the_cap_fails_closed(self):
        G.EVIDENCE_READ_CAP = 2048
        rc, g, m, out = self.run_gate()
        self.assertGreater(os.path.getsize(os.path.join(out, 'run-manifest.json')), G.EVIDENCE_READ_CAP)
        self.assertEqual((rc, g['execution_verdict'], g['acceptance_verdict']), (1, 'INVALID', 'INVALID'))
        self.assertTrue(any('read cap' in d for d in m['reasons']['GATE_INTERNAL_ERROR']['details']), m['reasons'])

    def test_a_negative_control_longer_than_the_cap_is_not_demonstrated(self):
        G.EVIDENCE_READ_CAP = 2048
        rc, g, m, out = self.run_gate('nc', 'nc-run', '--expect', 'REQUIRED_FAILED')
        self.assertEqual((rc, g['nc_result']), (1, 'MECHANISM_NOT_DEMONSTRATED'), m['reasons'])
        self.assertTrue(any('read cap' in d for d in m['reasons']['GATE_INTERNAL_ERROR']['details']), m['reasons'])


class PreExecutionScope(Hermetic):
    """V-G10: a candidate already known to violate the permitted surface is not built; one whose built artifact violates
    the contract is not executed; and only an accepted scope lets the CI job run other candidate-controlled scripts."""

    def test_protected_path_change_stops_before_build(self):
        self.write(self.cand, 'T/Harness.swift', b'// harness, edited by the pull request\n')
        self.commit()
        rc, g, m, _ = self.run_gate()
        self.assertIn('PROTECTED_PATH_CHANGED', m['stopped_before_build'])
        self.assertEqual((m['build_executed'], m['executed'], g['candidate_scope'], rc), (False, False, 'REJECTED_BEFORE_BUILD', 1))

    def test_removed_registration_stops_before_build(self):
        self.write(self.cand, 'T/main.swift', self.MAIN.replace('    ("testOne", a.testOne),\n', '').encode())
        self.commit()
        rc, g, m, _ = self.run_gate()
        self.assertIn('REQUIRED_NOT_REGISTERED', m['stopped_before_build'])
        self.assertEqual((m['build_executed'], g['candidate_scope']), (False, 'REJECTED_BEFORE_BUILD'))

    def test_changed_declaring_type_stops_before_build(self):
        self.write(self.cand, 'T/main.swift', self.MAIN.replace('SuiteA()', 'SuiteB()').encode())
        self.commit()
        rc, g, m, _ = self.run_gate()
        self.assertTrue({'TEST_IDENTITY_CHANGED', 'SUITE_CLASS_MISMATCH'} <= set(m['stopped_before_build']))
        self.assertEqual((m['build_executed'], g['candidate_scope']), (False, 'REJECTED_BEFORE_BUILD'))

    def test_unreadable_tree_stops_before_build(self):
        self.commit()
        real_git = G.git

        def git(cand, env, *args):
            if args and args[0] == 'ls-tree':
                return subprocess.CompletedProcess(args, 128, b'', b'simulated failure')
            return real_git(cand, env, *args)

        G.git = git
        rc, g, m, _ = self.run_gate()
        self.assertIn('CANDIDATE_NOT_GIT', g['reasons'])
        self.assertEqual((m['build_executed'], g['candidate_scope'], rc), (False, 'REJECTED_BEFORE_BUILD', 1))

    def test_a_path_recorded_twice_is_not_a_tree(self):
        real, entry = G.git, b'100644 blob ' + b'a' * 40 + b'\tScripts/verification/policy.json\0'
        try:
            G.git = lambda *args: subprocess.CompletedProcess(args, 0, entry, b'')
            self.assertEqual(len(G.tree_entries('.', {}, 'x')), 1)
            G.git = lambda *args: subprocess.CompletedProcess(args, 0, entry + entry.replace(b'a' * 40, b'b' * 40), b'')
            with self.assertRaises(G.GateError) as cm:
                G.tree_entries('.', {}, 'x')
            self.assertEqual(cm.exception.code, 'CANDIDATE_NOT_GIT')
        finally:
            G.git = real

    def test_the_base_must_be_a_commit_of_this_repository(self):
        self.commit()
        for i, base in enumerate(('HEAD', self.base[:12], '', '0' * 40, self.git('rev-parse', 'HEAD^{tree}'), '--all')):
            rc, g, m, _ = self.run_gate(f'o{i}', 'run', '--base=' + base)
            self.assertEqual((sorted(g['reasons']), m['build_executed'], g['candidate_scope'], rc), (['BASE_NOT_RESOLVED'], False, 'UNDETERMINED', 1), base)

    def test_infrastructure_failure_is_not_a_scope_decision(self):
        self.commit()

        def broken(env):
            raise G.GateError('TOOL_DISCOVERY_FAILED', 'simulated')

        G.resolve_tools = broken
        rc, g, m, _ = self.run_gate()
        self.assertEqual((m['build_executed'], g['candidate_scope'], rc), (False, 'UNDETERMINED', 1))

    def test_build_failure_leaves_the_scope_undetermined(self):
        self.commit()
        self.fake_build(script='exit 1')
        rc, g, m, _ = self.run_gate()
        self.assertIn('BUILD_FAILED', g['reasons'])
        self.assertEqual((m['build_executed'], m['executed'], g['candidate_scope'], rc), (True, False, 'UNDETERMINED', 1))

    def test_artifact_violation_stops_before_execution(self):
        self.commit()
        self.fake_build(tests=('SuiteA.testOne', 'SuiteA.testHidden'))
        rc, g, m, out = self.run_gate()
        self.assertIn('UNREGISTERED_DECLARED_TEST', m['stopped_before_execution'])
        self.assertEqual((m['build_executed'], m['executed'], os.path.exists(os.path.join(out, 'results.jsonl')), g['candidate_scope']),
                         (True, False, False, 'REJECTED_BEFORE_EXECUTION'))

    def test_failing_test_is_a_gate_failure_inside_an_accepted_scope(self):
        self.commit()
        self.fake_build('fail')
        rc, g, m, _ = self.run_gate()
        self.assertEqual((g['execution_verdict'], g['candidate_scope'], rc), ('FAIL', 'ACCEPTED', 1))

    def test_tree_mutated_by_the_run_is_no_longer_the_accepted_candidate(self):
        self.commit()
        self.fake_build('mutate-tree')
        rc, g, m, _ = self.run_gate()
        self.assertIn('CANDIDATE_MUTATED', g['reasons'])
        self.assertEqual((g['candidate_scope'], rc), ('REJECTED_AFTER_EXECUTION', 1))

    def test_missing_or_unreadable_evidence_is_never_accepted(self):
        self.commit()
        for i, (name, how) in enumerate((n, h) for n in G.MANDATORY_EVIDENCE for h in ('removed', 'unreadable', 'directory')):
            with self.subTest(f'{name} {how}'):
                shutil.rmtree(os.path.join(self.cand, '.build'), ignore_errors=True)
                self.fake_build(f'evidence {name} {how}')
                rc, g, m, _ = self.run_gate(f'o{i}')
                self.assertEqual(g['reasons']['EVIDENCE_MISSING']['details'], [f'{name}: missing or unreadable after the run'])
                self.assertEqual((g['acceptance_verdict'], rc, g['evidence'][name], g['candidate_scope']), ('INCOMPLETE', 1, None, 'ACCEPTED'))
                self.assertNotIn('GATE_INTERNAL_ERROR', g['reasons'])
                if name == 'stderr.txt':  # it carries no test result: the counters still say that everything passed
                    self.assertEqual((sorted(g['reasons']), g['counts']['required_pass'], g['counts']['required']), (['EVIDENCE_MISSING'], 1, 1))

    def test_a_gate_error_after_the_run_authorizes_nothing(self):
        self.commit()
        self.fake_build()
        real = G.validate_evidence

        def broken(*args, **kw):
            raise RuntimeError('simulated')
        G.validate_evidence = broken
        try:
            rc, g, m, _ = self.run_gate()
        finally:
            G.validate_evidence = real
        self.assertEqual((m['executed'], m['candidate_unchanged'], sorted(g['reasons'])), (True, True, ['GATE_INTERNAL_ERROR']))
        self.assertEqual((g['candidate_scope'], g['acceptance_verdict'], rc), ('UNDETERMINED', 'INVALID', 1))

    def test_a_planted_result_file_is_not_a_result(self):
        self.commit()
        self.fake_build('plant-result')
        printed = io.StringIO()
        with contextlib.redirect_stdout(printed), self.assertRaises(FileExistsError):  # the gate never overwrites; it ends without a result
            self.run_gate()
        self.assertEqual(printed.getvalue(), '')  # the job takes the scope from what is printed, so this run authorizes nothing

    def test_clean_candidate_is_built_and_executed(self):  # control: the stand-ins reach every stage
        self.commit()
        self.fake_build()
        rc, g, m, _ = self.run_gate()
        self.assertEqual((m['build_executed'], m['executed'], g['candidate_scope'], g['acceptance_verdict'], rc),
                         (True, True, 'ACCEPTED', 'PASS', 0))


class TrustInputs(Hermetic):
    """V-G10 with the repository's own path lists: any difference under a protected directory stops the run before the build,
    including a file that the base does not have."""

    def setUp(self):
        super().setUp()
        with open(os.path.join(HERE, 'policy.json'), encoding='utf-8') as f:
            lists = {k: v for k, v in json.load(f).items() if k in ('build_inputs', 'protected_paths')}
        for rel in ('.github/workflows/swift-tests.yml', '.github/PULL_REQUEST_TEMPLATE.md', 'Scripts/verification/test_aipet_gate.py',
                    'Sources/usagecore-tests/TestHarness.swift', 'Scripts/swiftpm.sh', 'Scripts/other.sh'):
            self.write(self.cand, rel, b'base\n')
        with open(self.policy, encoding='utf-8') as f:
            self.write(self.cand, 'Scripts/verification/policy.json', json.dumps(dict(json.load(f), **lists)).encode())
        self.new_base()
        self.pristine = self.cand

    def candidate(self, name, files):
        self.cand = os.path.join(self.tmp, name)
        shutil.copytree(self.pristine, self.cand)
        for rel, data in files.items():
            if data is None:
                os.remove(os.path.join(self.cand, rel))
            else:
                self.write(self.cand, rel, data)
        self.commit()

    def test_every_change_under_a_trust_input_stops_before_the_build(self):
        cases = [('PROTECTED_PATH_CHANGED', rel, b'changed\n') for rel in (
            '.github/workflows/swift-tests.yml', '.github/workflows/another.yml', '.github/actions/local/action.yml', '.github/CODEOWNERS',
            'Scripts/verification/test_aipet_gate.py', 'Scripts/verification/helper.py', 'Scripts/verification/sub/new.json',
            'Sources/usagecore-tests/TestHarness.swift', '.gitattributes', 'Scripts/.gitattributes', 'Sources/.gitattributes',
            'Sources/usagecore-tests/.gitattributes', 'Scripts/verification/.gitattributes')]
        cases += [('PROTECTED_PATH_CHANGED', '.github/PULL_REQUEST_TEMPLATE.md', None)]
        cases += [('BUILD_INPUT_CHANGED', rel, b'changed\n') for rel in (
            'Package.swift', 'Package@swift-6.swift', 'Package@swift-6.1.2.swift', 'package@Swift-6.swift', 'Package.resolved', '.swift-version',
            '.swiftpm/configuration/mirrors.json', 'Scripts/swiftpm.sh')]
        for i, (code, rel, data) in enumerate(cases):
            with self.subTest(rel):
                self.candidate(f'c{i}', {rel: data})
                rc, g, m, _ = self.run_gate(f'o{i}')
                self.assertEqual(m['stopped_before_build'], [code])
                self.assertEqual([d.split(': ')[0] for d in g['reasons'][code]['details']], [rel])  # the changed file is named
                self.assertEqual((m['build_executed'], g['candidate_scope'], rc), (False, 'REJECTED_BEFORE_BUILD', 1))

    def test_ordinary_candidates_are_not_affected(self):
        self.candidate('ordinary', {'T/New.swift': b'// new\n', 'Scripts/other.sh': b'changed\n', 'Scripts/new.sh': b'x\n', 'docs/x.md': b'x\n',
                                    'Packages.swift': b'// not a manifest name\n', 'github/workflows/x.yml': b'x\n', 'docs/.gitattributes': b'*.md text\n'})
        self.fake_build()
        rc, g, m, _ = self.run_gate()
        self.assertEqual((g['reasons'], g['candidate_scope'], g['acceptance_verdict'], rc), ({}, 'ACCEPTED', 'PASS', 0))

    def recorded(self, name, changes):
        """A candidate whose tree is written entry by entry: a case-insensitive volume cannot hold every tree that git can record. changes: {path: None,
        or (mode, content), or (mode, 'path in the base') to move that file's record}."""
        env, lines = dict(self.env, GIT_INDEX_FILE=os.path.join(self.tmp, name + '.index')), []
        self.git('read-tree', self.base, cwd=self.pristine, env=env)
        for path, new in changes.items():
            oid = '0' * 40 if new is None else 'a' * 40 if new[0] == '160000' else self.git('rev-parse', f'{self.base}:{new[1]}', cwd=self.pristine) if isinstance(new[1], str) \
                else self.git('hash-object', '-w', '--stdin', cwd=self.pristine, data=new[1])
            lines.append(f'{"0" if new is None else new[0]} {oid}\t{path}\0')
        self.git('update-index', '-z', '--index-info', cwd=self.pristine, env=env, data=''.join(lines).encode())
        commit = self.git('commit-tree', self.git('write-tree', cwd=self.pristine, env=env), '-p', self.base, '-m', name, cwd=self.pristine)
        self.git('update-ref', 'refs/heads/' + name, commit, cwd=self.pristine)
        self.cand = os.path.join(self.tmp, name)
        self.git('clone', '-q', '--no-checkout', self.pristine, self.cand, cwd=self.tmp)
        self.git('update-ref', '--no-deref', 'HEAD', commit)
        subprocess.run(['git', 'reset', '-q', '--hard'], cwd=self.cand, env=self.env, capture_output=True)  # names may collide on this volume; the gate reads the commit
        self.assertEqual(self.git('rev-parse', 'HEAD'), commit)

    def test_only_the_exact_recorded_entry_is_the_same_input(self):
        """macOS finds Scripts/verification/policy.json under Scripts/Verification/policy.json too. Comparing files through the volume would miss all of this."""
        mine = ['Scripts/verification/' + n for n in ('aipet_gate.py', 'policy.json', 'test_aipet_gate.py')]
        harness, scripts = 'Sources/usagecore-tests/TestHarness.swift', ['Scripts/other.sh', 'Scripts/swiftpm.sh']

        def move(files, old, new):
            return dict({f: None for f in files}, **{f.replace(old, new, 1): ('100644', f) for f in files})
        P, B = 'PROTECTED_PATH_CHANGED', 'BUILD_INPUT_CHANGED'
        cases = {'directory-case': (move(mine, 'verification', 'Verification'), {P: 6}), 'parent-case': (move(mine + scripts, 'Scripts', 'scripts'), {P: 6, B: 2}),
                 'github-case': (move(['.github/workflows/swift-tests.yml', '.github/PULL_REQUEST_TEMPLATE.md'], '.github', '.GitHub'), {P: 4}),
                 'ligature': (move(mine, 'verification', 'veri\ufb01cation'), {P: 6}), 'second-spelling': ({'Sources/usagecore-tests/TestHarne\u00df.swift': ('100644', b'x\n')}, {P: 1}),
                 'file-beside-it': ({'Scripts/VERIFICATION/extra.py': ('100644', b'x\n')}, {P: 1}), 'manifest-case': ({'package.swift': ('100644', b'x\n')}, {B: 1}),
                 'mode': ({mine[1]: ('100755', mine[1])}, {P: 1}), 'symlink': ({harness: ('120000', b'Other.swift')}, {P: 1}), 'submodule': (dict({f: None for f in mine}, **{
                     'Scripts/verification': ('160000', None)}), {P: 4}), 'file-for-directory': (dict({f: None for f in mine}, **{'Scripts/verification': ('100644', b'x\n')}), {P: 4}),
                 'parent-symlink': (dict({f: None for f in mine + scripts}, Scripts=('120000', b'Elsewhere')), {P: 4, B: 2}), 'removed': ({mine[2]: None}, {P: 1})}
        for name, (changes, counts) in cases.items():
            with self.subTest(name):
                self.recorded(name, changes)
                rc, g, m, _ = self.run_gate('out-' + name)
                named = {code: sorted(d.split(': ')[0] for d in g['reasons'].get(code, {'details': []})['details']) for code in (P, B)}
                self.assertEqual({k: len(v) for k, v in named.items() if v}, counts, named)
                self.assertTrue({p for v in named.values() for p in v} <= {G.shown(p) for p in changes}, named)  # the changed entries, by the name git records
                if name == 'ligature':  # it would look like the listed path in a log
                    self.assertIn('Scripts/veri\\ufb01cation/policy.json', named[P])
                self.assertEqual((m['build_executed'], g['candidate_scope'], rc), (False, 'REJECTED_BEFORE_BUILD', 1))
                self.assertIn(sorted(counts)[-1], m['stopped_before_build'])

    def test_only_a_regular_file_at_the_exact_path_is_the_test_registry(self):
        for name, changes in (('registry-case', {'T/main.swift': None, 'T/Main.swift': ('100644', 'T/main.swift')}), ('registry-gone', {'T/main.swift': None}),
                              ('registry-link', {'T/main.swift': ('120000', b'SuiteA.swift')})):
            with self.subTest(name):
                self.recorded(name, changes)
                rc, g, m, _ = self.run_gate('out-' + name)
                self.assertIn('candidate: no regular file is recorded at exactly T/main.swift', g['reasons']['REGISTRATION_UNPARSED']['details'])
                self.assertEqual((m['build_executed'], g['candidate_scope'], rc), (False, 'REJECTED_BEFORE_BUILD', 1))

    def test_long_lists_are_shortened_but_still_reject(self):
        self.recorded('many', {f'.github/n{i:03}.md': ('100644', b'x\n') for i in range(60)})
        rc, g, m, _ = self.run_gate()
        details = g['reasons']['PROTECTED_PATH_CHANGED']['details']
        self.assertEqual((len(details), details[-1], g['candidate_scope'], rc), (G.MAX_DETAILS + 1, '…(truncated)', 'REJECTED_BEFORE_BUILD', 1))
        with open(os.path.join(HERE, '..', '..', 'docs', 'verification', 'VERIFICATION-GATE.md'), encoding='utf-8') as f:
            self.assertIn(f'at most {G.MAX_DETAILS} of them', f.read())

    def test_every_spelling_this_volume_accepts_is_recognised(self):
        """Asks the volume itself: which single characters open a file named by an ASCII character or by a sequence that case folding can produce? Each must
        be the same name for the gate. On a case-sensitive volume there is nothing to find, and the comparison does not depend on it."""
        d, found = os.path.join(self.tmp, 'names'), 0
        os.mkdir(d)
        for name in [chr(c) for c in range(0x21, 0x7f) if chr(c) not in '/.'] + ['ff', 'ffi', 'ffl', 'fi', 'fl', 'ss', 'st']:
            self.write(d, name, name.encode())
        for c in range(0x80, 0x10000):
            if not 0xD800 <= c <= 0xDFFF and os.path.exists(os.path.join(d, chr(c))):
                with open(os.path.join(d, chr(c)), encoding='utf-8') as f:
                    self.assertEqual(G.fold(chr(c)), G.fold(f.read()), hex(c))
                found += 1
        folds = os.path.exists(os.path.join(self.tmp, 'NAMES'))
        print(f'volume folds case: {folds}; other characters that name an ASCII file: {found}', file=sys.stderr)
        self.assertEqual(folds, found > 0)

    def test_bootstrap_names_every_protected_file_it_introduces(self):
        self.new_base(without='Scripts/verification')
        self.candidate('bootstrap', {'.github/workflows/another.yml': b'x\n'})
        self.fake_build()
        rc, g, m, _ = self.run_gate('out', 'run', '--trust-mode', 'bootstrap')
        self.assertEqual((g['acceptance_verdict'], rc), ('OWNER_ACCEPTANCE_REQUIRED', 3))
        self.assertEqual([d.split(': ')[0] for d in g['reasons']['BOOTSTRAP_PROTECTED_PATHS']['details']], ['.github/workflows/another.yml'] +
                         [f'Scripts/verification/{n}' for n in ('aipet_gate.py', 'policy.json', 'test_aipet_gate.py')])

    def test_bootstrap_never_applies_to_a_base_with_verification_inputs(self):
        for name, moved in (('as-it-is', {}), ('another-spelling', {'Scripts/verification/' + n: 'Scripts/Verification/' + n for n in ('aipet_gate.py', 'policy.json', 'test_aipet_gate.py')}),
                            ('one-file-left', {'Scripts/verification/aipet_gate.py': None, 'Scripts/verification/policy.json': None})):
            with self.subTest(name):
                was = self.base
                self.recorded('base-' + name, {k: v for old, new in moved.items() for k, v in ((old, None), (new, ('100644', old))) if k})
                held = self.git('rev-parse', 'HEAD')
                self.recorded('pull-' + name, {})  # the candidate brings the gate at its usual place
                self.base = held
                rc, g, m, _ = self.run_gate('out-' + name, 'run', '--trust-mode', 'bootstrap')
                self.assertIn('BOOTSTRAP_NOT_APPLICABLE', g['reasons'])
                self.assertEqual((m['build_executed'], g['candidate_scope'], rc), (False, 'REJECTED_BEFORE_BUILD', 1))
                self.base = was


class WorkflowBoundary(unittest.TestCase):
    """The steps after the gate run scripts from the candidate's tree. Each must require the gate's own scope decision."""

    GUARD = "if: ${{ !cancelled() && steps.gate.outputs.candidate_execution == 'authorized' }}"

    def steps(self):
        p = os.path.join(HERE, '..', '..', '.github', 'workflows', 'swift-tests.yml')
        with open(p, encoding='utf-8') as f:
            text = re.sub(r'^ *#.*\n', '', f.read(), flags=re.M)  # whole-line comments sit between steps
        return ['      - ' + s for s in re.split(r'^      - ', text[text.index('    steps:\n'):], flags=re.M)[1:]]

    def test_every_later_step_requires_an_accepted_scope(self):
        steps = self.steps()
        gate = [i for i, s in enumerate(steps) if re.search(r'^        id: gate$', s, re.M)]
        self.assertEqual(len(gate), 1)
        later = steps[gate[0] + 1:]
        self.assertGreaterEqual(len(later), 3)
        for s in later:
            self.assertEqual(re.findall(r'^        (if: .*)$', s, re.M), [self.GUARD], s)
        for s in steps[:gate[0]]:  # nothing before the decision runs a file from the candidate
            self.assertNotRegex(s, r'Scripts/|swift (?:build|run|test|package)|continue-on-error')

    GATE, POLICY = 'Scripts/verification/aipet_gate.py', 'Scripts/verification/policy.json'
    PINNED = '389928bf1088f5abfd72824f33eb0613885a35c1'

    def run_step(self, base, pull, upto=None, event='pull_request', pin=False, broken_git=None):
        """Runs the gate step's own script in a checkout of a merge commit. base and pull: {path: content}. pin: this base is the bootstrap base.
        Returns (exit status, stdout, the step's output file, the directory that the step used, the base commit)."""
        step = [s for s in self.steps() if 'id: gate' in s][0]
        script = textwrap.dedent(step[step.index('          set -euo pipefail'):step.index(upto) if upto else len(step)])
        tmp = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp)
        env = {'PATH': G.SAFE_PATH, 'HOME': tmp, 'GIT_CONFIG_NOSYSTEM': '1', 'GIT_DEFAULT_HASH': 'sha1', 'LANG': 'C', 'GITHUB_EVENT_NAME': event, 'RUNNER_TEMP': tmp + '/rt', 'GITHUB_OUTPUT': tmp + '/output',
               'GITHUB_WORKSPACE': tmp + '/repo', 'GITHUB_RUN_ID': '1', 'GITHUB_RUN_ATTEMPT': '1', 'GIT_AUTHOR_NAME': 't', 'GIT_AUTHOR_EMAIL': 't@invalid', 'GIT_COMMITTER_NAME': 't',
               'GIT_COMMITTER_EMAIL': 't@invalid'}
        repo = os.path.join(tmp, 'repo')
        os.makedirs(repo)

        def git(*args, data=None):
            return subprocess.run(['git', '-c', 'commit.gpgsign=false', '-c', 'core.ignorecase=false', *args], cwd=repo, env=env, check=True, capture_output=True, input=data, text=True).stdout.strip()

        def commit(files, *parents):  # written entry by entry, so that the recorded names do not depend on this volume
            git('read-tree', '--empty')
            git('update-index', '--index-info', data=''.join(f'100644 {git("hash-object", "-w", "--stdin", data=v)}\t{k}\n' for k, v in files.items()))
            return git('commit-tree', git('write-tree'), *[x for p in parents for x in ('-p', p)], '-m', 'x')
        git('init', '-q')
        first = commit(base)
        head = commit(pull, first)
        git('checkout', '-q', '-f', '--detach', git('commit-tree', head + '^{tree}', '-p', first, '-p', head, '-m', 'merge') if event == 'pull_request' else first)
        self.assertEqual(script.count(self.PINNED), 1)
        script = script.replace(self.PINNED, first) if pin else script
        if broken_git:  # a git that fails for one command
            os.makedirs(tmp + '/bin')
            with open(tmp + '/bin/git', 'w', encoding='utf-8') as f:
                f.write(f'#!/bin/sh\n[ "$1" = {broken_git} ] && {{ echo "fatal: unreadable" >&2; exit 128; }}\nexec /usr/bin/git "$@"\n')
            os.chmod(tmp + '/bin/git', 0o755)
            env['PATH'] = tmp + '/bin:' + env['PATH']
        r = subprocess.run(['/bin/bash', '-e', '-c', script], cwd=repo, env=env, capture_output=True, text=True)
        output = ''
        if os.path.exists(tmp + '/output'):
            with open(tmp + '/output', encoding='utf-8') as f:
                output = f.read()
        return r.returncode, r.stdout, output, tmp + '/rt/aipet-gate', first

    def test_the_gate_comes_from_the_base_commit_and_bootstrap_is_one_pinned_transition(self):
        """A base without its gate must not fall back to bootstrap, where the pull request's own gate would run: not when the gate was deleted, not when it was
        renamed by case only (which macOS cannot see), not when git fails. This runs the step's own script up to the start of the gate."""
        own, theirs = {self.GATE: 'base gate', self.POLICY: 'base policy'}, {self.GATE: 'candidate gate', self.POLICY: 'candidate policy'}
        renamed = {k.replace('verification', 'Verification'): v for k, v in own.items()}
        for name, base, options, mode, source in (
                ('gate in the base', own, {}, 'base-controlled', 'base'), ('the pinned base', {'x': 'b'}, {'pin': True}, 'bootstrap', 'candidate'),
                ('another base without a gate', {'x': 'b'}, {}, 'base-controlled', None), ('renamed by case only', renamed, {}, 'base-controlled', None),
                ('policy missing', {self.GATE: 'base gate'}, {}, 'base-controlled', None), ('git error', own, {'broken_git': 'cat-file'}, 'base-controlled', None),
                ('not exported', dict(own, **{'.gitattributes': 'Scripts/verification export-ignore'}), {}, 'base-controlled', 'base'),
                ('push', own, {'event': 'push'}, 'trusted-ref', 'base'), ('push without a gate', {'x': 'b'}, {'event': 'push'}, 'trusted-ref', None)):
            with self.subTest(name):
                rc, out, output, used, first = self.run_step(base, theirs, '          rc=0\n', **options)
                self.assertTrue(out.startswith(f'trust mode: {mode}; base: {first}\n'), out)
                self.assertEqual((rc, '::error title=Verification input missing::' in out, output), (0, False, '') if source else (1, True, ''))
                if source:
                    for n in ('aipet_gate.py', 'policy.json'):
                        with open(os.path.join(used, 'gate', n), encoding='utf-8') as f:
                            self.assertEqual(f.read(), f'{source} {"gate" if n.endswith(".py") else "policy"}')
        with open(os.path.join(HERE, '..', '..', 'docs', 'verification', 'VERIFICATION-GATE.md'), encoding='utf-8') as f:
            self.assertIn(self.PINNED, f.read())

    def test_the_authorization_follows_the_result_that_the_gate_printed(self):
        """Runs the whole step with stand-in gates. A file in the output directory, which the tested process can write, never authorizes anything, and
        a step that authorizes nothing fails even if the gate exits 0: a green check must not hide skipped steps."""
        line = 'AIPET_GATE run_class=formal trust_mode=base-controlled execution={} acceptance={} candidate_scope={} nc_result=None reasons={{}} counts={{}}'
        plant = 'open(out + "/GATE.json", "w").write(\'{"candidate_scope": "ACCEPTED"}\')\n'
        for name, body, rc, authorized in (
                ('accepted', f'print({line.format("PASS", "PASS", "ACCEPTED")!r})', 0, True), ('a test failed', f'print({line.format("FAIL", "FAIL", "ACCEPTED")!r}); sys.exit(1)', 1, True),
                ('scope rejected', plant + f'print({line.format("INCOMPLETE", "INCOMPLETE", "REJECTED_BEFORE_BUILD")!r}); sys.exit(1)', 1, False),
                ('gate error after the run', plant + f'print({line.format("INVALID", "INVALID", "UNDETERMINED")!r}); sys.exit(1)', 1, False),
                ('no result', plant + 'raise RuntimeError("simulated")', 1, False), ('two results', plant + f'print({line.format("PASS", "PASS", "ACCEPTED")!r}); print({line.format("PASS", "PASS", "ACCEPTED")!r})', 1, False),
                ('a negative control', plant + f'print({line.format("PASS", "PASS", "ACCEPTED").replace("formal", "negative-control")!r})', 1, False)):
            with self.subTest(name):
                gate = 'import os, sys\nout = sys.argv[sys.argv.index("--out") + 1]\nos.makedirs(out)\n' + body + '\n'
                got, out, output, _, _ = self.run_step({self.GATE: gate, self.POLICY: '{}'}, {self.GATE: gate, self.POLICY: '{}'})
                self.assertEqual((got, output), (rc, 'candidate_execution=authorized\n' if authorized else ''), out)
                self.assertEqual('::error title=Candidate scope not accepted::' in out, not authorized)

    def test_only_an_accepted_scope_writes_the_authorization(self):
        step = [s for s in self.steps() if 'id: gate' in s][0]
        self.assertEqual(step.count('GITHUB_OUTPUT'), 1)
        self.assertRegex(step, r'if \[ "\$SCOPE" = "ACCEPTED" \]; then\n\s+echo "candidate_execution=authorized" >> "\$GITHUB_OUTPUT"\n\s+else\n')
        self.assertNotIn('continue-on-error', step)
        self.assertEqual(re.findall(r'(?m)^ *SCOPE=.*$', step)[0].split('|')[0].strip(), 'SCOPE="$(printf \'%s\\n\' "$SUMMARY"')

    def test_untrusted_output_is_printed_with_workflow_commands_stopped(self):
        step = [s for s in self.steps() if 'id: gate' in s][0]
        stop, resume = step.index('echo "::stop-commands::$T"'), step.index('echo "::$T::"')
        run = step.index('aipet_gate.py" run ')
        self.assertLess(run, step.index('T="$(python3 -I -c'))  # the token does not exist while candidate code runs
        for untrusted in ('cat "$W/out/GATE.json"', 'tail -n 40 "$W/out/stdout.txt"'):
            self.assertEqual(step.count(untrusted), 1)
            self.assertTrue(stop < step.index(untrusted) < resume, untrusted)

    def test_only_pull_requests_against_main_are_checked(self):
        with open(os.path.join(HERE, '..', '..', '.github', 'workflows', 'swift-tests.yml'), encoding='utf-8') as f:
            text = re.sub(r'^ *#.*\n', '', f.read(), flags=re.M)
        self.assertRegex(text, r'(?m)^on:\n  pull_request:\n    branches: \[main\]\n  push:\n    branches: \[main\]\n')

    def test_other_pull_request_workflows_have_no_build_step_and_hold_no_credentials(self):
        """They run scripts from the pull request whatever this gate decides. Those scripts can build and run anything, which no check of the workflow file can
        prevent; what can be checked is that the file itself builds nothing and gives them nothing of value."""
        d, seen = os.path.join(HERE, '..', '..', '.github', 'workflows'), []
        for name in sorted(os.listdir(d)):
            with open(os.path.join(d, name), encoding='utf-8') as f:
                text = re.sub(r'(?m)(^| +)#.*$', '', f.read())
            if name == 'swift-tests.yml' or not re.search(r'(?m)^ +pull_request\w*:|^on:.*pull_request|^ +- pull_request', text):
                continue
            seen.append(name)
            with self.subTest(name):
                self.assertNotRegex(text, r'pull_request_target|\$\{\{[^}]*\bsecrets\b|secrets: *inherit|\bswiftc?\b|swiftpm\.sh|build-app\.sh|xcodebuild|xcrun')
                self.assertRegex(text, r'(?m)^permissions:\n  contents: read\n(?! )')
                self.assertEqual(len(re.findall(r'(?m)^ *permissions:', text)), 1)
                self.assertEqual(text.count('actions/checkout@'), text.count('persist-credentials: false'))
        self.assertEqual(seen, ['pricing-lifecycle-tests.yml', 'pricing-validate.yml', 'statusline-hook-tests.yml'])
        with open(os.path.join(HERE, '..', '..', 'docs', 'verification', 'VERIFICATION-GATE.md'), encoding='utf-8') as f:
            doc = f.read()
        self.assertEqual([n for n in seen if f'| `{n[:-4]}` |' not in doc], [])  # the document lists every one of them
        self.assertIn('can build and run the package themselves', doc)


if __name__ == '__main__':
    unittest.main(verbosity=1)

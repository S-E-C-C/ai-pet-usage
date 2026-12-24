#!/usr/bin/env python3
"""Validator-level controls for aipet_gate (stdlib unittest). Run: python3 -I Scripts/verification/test_aipet_gate.py

These are synthetic-record controls: they prove the gate's classification of malformed, contradictory or
forged-looking evidence (V-G1..V-G5, V-G9..V-G11). They do not execute Swift (the scope tests drive the pipeline with
stand-in shell commands). Executable controls against the real test binary (substituted binary, nonce override,
resource drift, identity change, scope rejection, mutation kills) are run separately with `aipet_gate.py nc-run` and
recorded outside this file.
"""
import importlib.util
import json
import os
import re
import shutil
import subprocess
import tempfile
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
         'exit_code': exit_code, 'timed_out': False, 'timeout_s': 60, 'limits': LIMITS,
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
        codes = set(re.findall(r"(?:add\(\w+, |GateError\()'([A-Z][A-Z0-9_]+)'", src))
        codes |= set(re.findall(r"'([A-Z][A-Z0-9_]+)' if ", src)) | set(re.findall(r" else '([A-Z][A-Z0-9_]+)'", src))
        verdict_names = set(G.SEVERITY) | {'INFO', 'NOT_REJECTED', 'MECHANISM_NOT_DEMONSTRATED', 'REJECTED_AS_EXPECTED',
                                           'OWNER_ACCEPTANCE_REQUIRED', 'NOT_ACCEPTANCE'}
        self.assertEqual(verdict_names & set(G.REASON_STATE), set())  # no reason code shadows a verdict name
        codes -= verdict_names
        self.assertGreater(len(codes), 50)  # the scan must actually find the emitted codes
        self.assertEqual(sorted(codes - set(G.REASON_STATE)), [])
        self.assertEqual(sorted(G.STOP_BEFORE_BUILD - set(G.REASON_STATE)), [])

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

    def test_malformed_policies_rejected(self):
        with open(os.path.join(HERE, 'policy.json'), 'rb') as f:
            good = json.loads(f.read())
        d = tempfile.mkdtemp()
        try:
            variants = [dict(good, extra=1), dict(good, timeout_seconds='60'),
                        dict(good, conditional=[{'suite': 'A', 'test': 'testX'}]),
                        dict(good, record_version=1), dict(good, limits={'max_record_bytes': True})]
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


class Revalidation(unittest.TestCase):
    """V-G5: revalidation never erases an original non-PASS and research copies never become acceptance."""

    def make_original(self, d, original_reasons, run_class='formal', trust_mode='base-controlled', m_over=None,
                      g_over=None, **exp_over):
        l, o, x = make_run()
        os.makedirs(d)
        with open(os.path.join(d, 'results.jsonl'), 'w') as f:
            f.write('\n'.join(seal(l)) + '\n')
        with open(os.path.join(d, 'stdout.txt'), 'w') as f:
            f.write('\n'.join(o) + '\n')
        e = exp(x, **exp_over)
        m = {'run_class': run_class, 'trust_mode': trust_mode, 'label': 'synthetic',
             'expectations': {k: v for k, v in e.items() if k not in ('registered', 'required', 'conditional')},
             'inventory': {k: e[k] for k in ('registered', 'required', 'conditional')}}
        m.update(m_over or {})
        G.write_json_x(os.path.join(d, 'run-manifest.json'), m)
        g = {'run_class': run_class, 'trust_mode': trust_mode, 'label': 'synthetic',
             'execution_verdict': G.verdict_of(original_reasons), 'acceptance_verdict': 'x',
             'reasons': {k: {'state': G.REASON_STATE[k], 'details': v} for k, v in original_reasons.items()},
             'manifest_sha256': G.sha256_file(os.path.join(d, 'run-manifest.json')),
             'evidence': {n: G.sha256_file(os.path.join(d, n)) for n in ('results.jsonl', 'stdout.txt')}}
        g.update(g_over or {})
        G.write_json_x(os.path.join(d, 'GATE.json'), g)

    def reval(self, d, *extra):
        out = d + '-reval-' + str(len(os.listdir(os.path.dirname(d))))
        rc = G.main(['revalidate', '--run-dir', d, '--out', out] + list(extra))
        with open(os.path.join(out, 'REVALIDATION.json')) as f:
            return rc, json.load(f)

    def setUp(self):
        self.tmp = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def test_clean_original_revalidates(self):
        d = os.path.join(self.tmp, 'ok')
        self.make_original(d, {'CONDITIONAL_SKIPPED': ['SuiteB.testCond']})
        rc, rv = self.reval(d)
        self.assertEqual((rc, rv['revalidation_verdict'], rv['final_acceptance_verdict']), (0, 'PASS', 'PASS'))
        self.assertIn('not_rechecked', rv['revalidation_scope'])

    def test_original_invalid_is_preserved(self):
        d = os.path.join(self.tmp, 'inv')
        self.make_original(d, {'BINARY_CHANGED_DURING_RUN': ['x']})
        rc, rv = self.reval(d)
        self.assertEqual(rv['revalidation_verdict'], 'PASS')
        self.assertEqual(rv['final_acceptance_verdict'], 'INVALID')
        self.assertIn('BINARY_CHANGED_DURING_RUN', rv['original_reasons'])
        self.assertEqual(rc, 1)

    def test_original_timeout_is_preserved(self):
        d = os.path.join(self.tmp, 'to')
        self.make_original(d, {'TIMEOUT': ['x']}, timed_out=True)
        rc, rv = self.reval(d)
        self.assertNotEqual(rv['revalidation_verdict'], 'PASS')
        self.assertEqual(rv['final_acceptance_verdict'], 'INCOMPLETE')

    def test_tampered_evidence_detected(self):
        d = os.path.join(self.tmp, 'tamper')
        self.make_original(d, {})
        with open(os.path.join(d, 'stdout.txt'), 'a') as f:
            f.write('\n')
        rc, rv = self.reval(d)
        self.assertIn('EVIDENCE_HASH_MISMATCH', rv['reasons'])
        self.assertEqual(rv['final_acceptance_verdict'], 'INVALID')

    def test_research_copies_never_accept(self):
        d = os.path.join(self.tmp, 'research')
        self.make_original(d, {})
        rc, rv = self.reval(d, '--research-control', '--results', os.path.join(d, 'results.jsonl'))
        self.assertEqual(rv['revalidation_verdict'], 'PASS')
        self.assertEqual(rv['final_acceptance_verdict'], 'NOT_ACCEPTANCE')
        self.assertEqual(rc, 1)

    def test_nc_original_never_accepts(self):
        d = os.path.join(self.tmp, 'nc')
        self.make_original(d, {}, run_class='negative-control')
        rc, rv = self.reval(d)
        self.assertEqual(rv['final_acceptance_verdict'], 'NOT_ACCEPTANCE')

    def test_bootstrap_original_needs_owner(self):
        d = os.path.join(self.tmp, 'boot')
        self.make_original(d, {'BOOTSTRAP_SELF_INTRODUCED_GATE': ['x']}, trust_mode='bootstrap')
        rc, rv = self.reval(d)
        self.assertEqual(rv['final_acceptance_verdict'], 'OWNER_ACCEPTANCE_REQUIRED')

    def test_malformed_original_records_are_classified_not_crashes(self):
        cases = {
            'inv-type': dict(m_over={'inventory': {'registered': 5, 'required': [], 'conditional': []}}),
            'exp-type': dict(m_over={'expectations': ['x']}),
            'mode-mismatch': dict(g_over={'trust_mode': 'bootstrap'}),
            'mode-unknown': dict(trust_mode='weird'),
            'no-evidence': dict(g_over={'evidence': None}),
            'verdict-type': dict(g_over={'execution_verdict': ['PASS']}),
        }
        for name, kw in cases.items():
            d = os.path.join(self.tmp, name)
            self.make_original(d, {}, **kw)
            rc, rv = self.reval(d)
            self.assertIn(rv['final_acceptance_verdict'], ('INVALID',), name)
            self.assertEqual(rc, 1, name)
            self.assertNotIn('GATE_INTERNAL_ERROR', rv['reasons'], name)
        d = os.path.join(self.tmp, 'non-object')
        self.make_original(d, {})
        with open(os.path.join(d, 'GATE.json'), 'w') as f:
            f.write('[1]')
        rc, rv = self.reval(d)
        self.assertIn('ORIGINAL_EVIDENCE_INVALID', rv['reasons'])
        self.assertEqual(rv['final_acceptance_verdict'], 'INVALID')

    def test_recorded_pass_cannot_hide_its_own_invalid_reason(self):
        d = os.path.join(self.tmp, 'lie')
        self.make_original(d, {'NONCE_MISMATCH': ['x']}, g_over={'execution_verdict': 'PASS'})
        rc, rv = self.reval(d)
        self.assertEqual(rv['original_execution_verdict'], 'INVALID')
        self.assertEqual(rv['final_acceptance_verdict'], 'INVALID')

    def test_unrecorded_evidence_file_is_a_mismatch(self):
        d = os.path.join(self.tmp, 'appeared')
        self.make_original(d, {}, g_over={'evidence': {'stdout.txt': 'f' * 64}})
        rc, rv = self.reval(d)
        self.assertIn('EVIDENCE_HASH_MISMATCH', rv['reasons'])
        self.assertEqual(rv['final_acceptance_verdict'], 'INVALID')

    def test_substituted_evidence_requires_research_flag(self):
        with self.assertRaises(SystemExit):
            G.main(['revalidate', '--run-dir', self.tmp, '--out', self.tmp + '/x', '--results', 'r.jsonl'])

    def test_exit_status_follows_final_verdict(self):
        d = os.path.join(self.tmp, 'boot-rc')
        self.make_original(d, {'BOOTSTRAP_SELF_INTRODUCED_GATE': ['x']}, trust_mode='bootstrap')
        rc, rv = self.reval(d)
        self.assertEqual((rv['final_acceptance_verdict'], rc), ('OWNER_ACCEPTANCE_REQUIRED', 3))

    def test_hash_checked_bytes_are_the_validated_bytes(self):
        d = os.path.join(self.tmp, 'race')
        self.make_original(d, {})
        res = os.path.join(d, 'results.jsonl')
        with open(res, 'rb') as f:
            objs = [json.loads(x) if x else None for x in f.read().split(b'\n')]
        for o in objs:  # a different but internally consistent ledger: one assertion moves from testOne to testTwo
            if o and o.get('kind') == 'result':
                o['assertions'] += {'testOne': -1, 'testTwo': 1}.get(o['test'], 0)
        swapped = b'\n'.join(json.dumps(o, sort_keys=True, separators=(',', ':')).encode() if o else b'' for o in objs)
        opens, real_open = [], open

        def racing_open(p, mode='r', *args, **kw):  # the file is replaced right after it is first read
            if os.path.realpath(str(p)) == os.path.realpath(res) and 'r' in mode:
                opens.append(mode)
                if len(opens) == 2:
                    with real_open(res, 'wb') as f:
                        f.write(swapped)
            return real_open(p, mode, *args, **kw)

        G.open = racing_open
        try:
            rc, rv = self.reval(d)
        finally:
            del G.open
        # the bytes that were hash-checked must be the bytes that were validated (or the swap must be caught)
        self.assertTrue(len(opens) == 1 or 'EVIDENCE_HASH_MISMATCH' in rv['reasons'], (len(opens), rv['reasons']))

    def test_stderr_is_bound_too(self):
        d = os.path.join(self.tmp, 'stderr')
        self.make_original(d, {})
        with open(os.path.join(d, 'stderr.txt'), 'w') as f:
            f.write('appeared after the run\n')
        rc, rv = self.reval(d)
        self.assertIn('EVIDENCE_HASH_MISMATCH', rv['reasons'])
        self.assertEqual(rv['final_acceptance_verdict'], 'INVALID')

    def test_containment_failure_is_rederived(self):
        d = os.path.join(self.tmp, 'leftover')
        # the recorded GATE.json carries no reason, but the manifest still records the leftover processes
        self.make_original(d, {}, leftover_group_processes=True)
        rc, rv = self.reval(d)
        self.assertIn('LEFTOVER_PROCESSES', rv['reasons'])
        self.assertEqual((rv['final_acceptance_verdict'], rc), ('INCOMPLETE', 1))


class NegativeControlSeparation(unittest.TestCase):
    """V-G11."""

    def test_formal_run_has_no_nc_options(self):
        base = ['run', '--candidate', 'c', '--base-tree', 'b', '--policy', 'p', '--trust-mode', 'bootstrap',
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
        self.assertEqual(G.acceptance_for('bootstrap', 'FAIL'), 'FAIL')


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
    """§4.5: only accepted evidence exits 0, so bootstrap self-certification cannot turn the required check green."""

    def test_mapping(self):
        self.assertEqual(G.exit_status('PASS'), 0)
        self.assertEqual(G.exit_status('OWNER_ACCEPTANCE_REQUIRED'), 3)
        for v in ('INCOMPLETE', 'FAIL', 'INVALID', 'NOT_ACCEPTANCE', 'unexpected'):
            self.assertEqual(G.exit_status(v), 1, v)

    def run_with(self, trust_mode, codes):
        d = tempfile.mkdtemp()
        real = G.pipeline

        def fake_pipeline(a, run_class, nc, m, reasons, stats):
            for c in codes:
                G.add(reasons, c, 'synthetic')

        G.pipeline = fake_pipeline
        try:
            rc = G.main(['run', '--candidate', d, '--base-tree', d, '--policy', 'p', '--trust-mode', trust_mode,
                         '--out', os.path.join(d, 'out'), '--work', os.path.join(d, 'work')])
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


class PreExecutionScope(unittest.TestCase):
    """V-G10: a candidate already known to violate the permitted surface is not built; one whose built artifact
    violates the contract is not executed. The pipeline runs for real with stand-in build commands."""

    MAIN = 'let a = SuiteA()\nrunSuite("SuiteA", [\n    ("testOne", a.testOne),\n])\n'

    def setUp(self):
        self.tmp = os.path.realpath(tempfile.mkdtemp())
        self.env = {'PATH': G.SAFE_PATH, 'HOME': self.tmp, 'GIT_CONFIG_NOSYSTEM': '1', 'LANG': 'C',
                    'GIT_AUTHOR_NAME': 't', 'GIT_AUTHOR_EMAIL': 't@invalid', 'GIT_COMMITTER_NAME': 't',
                    'GIT_COMMITTER_EMAIL': 't@invalid'}
        self.base, self.cand = os.path.join(self.tmp, 'base'), os.path.join(self.tmp, 'cand')
        with open(os.path.join(HERE, 'aipet_gate.py'), 'rb') as f:
            gate = f.read()
        policy = {'schema': G.POLICY_SCHEMA, 'record_version': G.RECORD_VERSION, 'test_main': 'T/main.swift',
                  'test_sources': 'T', 'test_module': 'T', 'test_product': 'tbin', 'aux_products': [],
                  'runtime_bundles': [], 'build_inputs': ['Package.swift'],
                  'protected_paths': ['Scripts/verification/policy.json', 'T/Harness.swift'], 'conditional': [],
                  'timeout_seconds': 60, 'limits': LIMITS}
        for root in (self.base, self.cand):
            for rel, data in (('Scripts/verification/aipet_gate.py', gate),
                              ('Scripts/verification/policy.json', json.dumps(policy, indent=1).encode()),
                              ('Package.swift', b'// package\n'), ('T/main.swift', self.MAIN.encode()),
                              ('T/Harness.swift', b'// harness\n'),
                              ('T/SuiteA.swift', b'final class SuiteA { func testOne() {} }\n'),
                              ('.gitignore', b'.build/\n')):
                self.write(root, rel, data)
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

    def commit(self):
        for c in (['git', 'init', '-q'], ['git', 'add', '-A'],
                  ['git', '-c', 'commit.gpgsign=false', 'commit', '-q', '-m', 'candidate']):
            subprocess.run(c, cwd=self.cand, env=self.env, check=True, capture_output=True)

    def run_pipeline(self):
        a = type('Args', (), {})()
        a.candidate, a.base_tree, a.trust_mode = self.cand, self.base, 'base-controlled'
        a.policy = os.path.join(self.base, 'Scripts/verification/policy.json')
        a.label, a.base_label, a.builder = 't', '', 'swift'
        a.out, a.work = os.path.join(self.tmp, 'out'), os.path.join(self.tmp, 'work')
        os.makedirs(a.out)
        m, reasons = {}, {}
        G.pipeline(a, 'formal', {}, m, reasons, {})
        return m, reasons

    def fake_build(self, executes_marker):
        """Stand-in build: places an executable that leaves a marker if the gate ever runs it."""
        tbin = os.path.join(self.tmp, 'tbin')
        with open(tbin, 'w') as f:
            f.write(f'#!/bin/sh\n/usr/bin/touch {executes_marker}\n')
        os.chmod(tbin, 0o755)
        bin_dir = os.path.join(self.cand, '.build', 'debug')
        G.builder_cmd = lambda builder, extra: (['/bin/echo', bin_dir] if extra == ['--show-bin-path'] else
                                                ['/bin/sh', '-c', f'/bin/mkdir -p {bin_dir} && /bin/cp {tbin} {bin_dir}/tbin'])

    def test_protected_path_change_stops_before_build(self):
        self.write(self.cand, 'T/Harness.swift', b'// harness, edited by the pull request\n')
        self.commit()
        m, r = self.run_pipeline()
        self.assertIn('PROTECTED_PATH_CHANGED', m['stopped_before_build'])
        self.assertEqual((m['build_executed'], m['executed']), (False, False))

    def test_removed_registration_stops_before_build(self):
        self.write(self.cand, 'T/main.swift', self.MAIN.replace('    ("testOne", a.testOne),\n', '').encode())
        self.commit()
        m, r = self.run_pipeline()
        self.assertIn('REQUIRED_NOT_REGISTERED', m['stopped_before_build'])
        self.assertFalse(m['build_executed'])

    def test_changed_declaring_type_stops_before_build(self):
        self.write(self.cand, 'T/main.swift', self.MAIN.replace('SuiteA()', 'SuiteB()').encode())
        self.commit()
        m, r = self.run_pipeline()
        self.assertTrue({'TEST_IDENTITY_CHANGED', 'SUITE_CLASS_MISMATCH'} <= set(m['stopped_before_build']))
        self.assertFalse(m['build_executed'])

    def test_unreadable_index_stops_before_build(self):
        self.commit()
        real_git = G.git

        def git(cand, env, *args):
            if args and args[0] == 'ls-files':
                return subprocess.CompletedProcess(args, 128, b'', b'simulated failure')
            return real_git(cand, env, *args)

        G.git = git
        m, r = self.run_pipeline()
        self.assertIn('CANDIDATE_NOT_GIT', r)
        self.assertFalse(m['build_executed'])

    def test_artifact_violation_stops_before_execution(self):
        self.commit()
        marker = os.path.join(self.tmp, 'executed')
        self.fake_build(marker)
        G.binary_tests = lambda binary, tools, module, env: {'SuiteA.testOne', 'SuiteA.testHidden'}
        m, r = self.run_pipeline()
        self.assertIn('UNREGISTERED_DECLARED_TEST', m['stopped_before_execution'])
        self.assertEqual((m['build_executed'], m['executed'], os.path.exists(marker)), (True, False, False))

    def test_clean_candidate_is_built_and_executed(self):  # control: the stand-ins reach both stages
        self.commit()
        marker = os.path.join(self.tmp, 'executed')
        self.fake_build(marker)
        G.binary_tests = lambda binary, tools, module, env: {'SuiteA.testOne'}
        m, r = self.run_pipeline()
        self.assertNotIn('stopped_before_build', m)
        self.assertNotIn('stopped_before_execution', m)
        self.assertEqual((m['build_executed'], m['executed'], os.path.exists(marker)), (True, True, True))
        self.assertIn('RESULTS_MISSING', r)  # the stand-in writes no ledger: executed, and still not PASS


if __name__ == '__main__':
    unittest.main(verbosity=1)

# Required-test verification gate

This is the normative contract for how CI decides that the `usagecore-tests` suite passed.
Implementation: `Scripts/verification/aipet_gate.py` (Python 3.9+ stdlib only). Policy:
`Scripts/verification/policy.json`. Validator-level controls: `Scripts/verification/test_aipet_gate.py`.

The suite is a custom XCTest-shaped harness (`Sources/usagecore-tests/TestHarness.swift`): tests are
registered by hand in `Sources/usagecore-tests/main.swift`. An exit code of 0 alone never proved that every
test ran, so the gate checks the run itself.

## Which command can accept what

| Command | Purpose | Acceptance | Exit 0 |
|---|---|---|---|
| `run` | Formal execution | The only command that can accept, and only as the live result of a trusted invocation (see *CI trust boundary*) | Acceptance verdict `PASS` |
| `nc-run` | Research negative control | Always `NOT_ACCEPTANCE` | Never |
| `revalidate` | Diagnostic: are the recorded files of one run mutually consistent? | Always `NOT_ACCEPTANCE` | Never |

A directory of recorded evidence never establishes acceptance. `GATE.json` records what a `run` concluded; it is not a
credential, because anyone who can write the directory can write a different conclusion. Acceptance is the exit status
of `run` inside the trusted workflow. A `run` PASS obtained anywhere else is developer evidence.

## What a gate PASS means

A `run` acceptance verdict of `PASS` (exit 0; base-controlled or trusted-ref mode) means all of the following
were checked by the gate for one execution:

1. **Pre-build scope (nothing candidate-controlled runs before these):** the candidate is a clean git checkout
   (no modified, untracked or ignored files, no `.build`), has no tracked symlinks or submodules, its build
   inputs (`Package.swift`, `Package.resolved`, `.swift-version`, `.swiftpm`, `Scripts/swiftpm.sh`) are
   byte-identical to the trusted base, it changes no protected path (the gate, the policy, the workflow, the
   harness), every registration is attributable, each suite runs methods of its own type, and every test
   registered in the trusted base is still registered with the same declaring type and method. Otherwise the gate
   stops before building. In bootstrap mode (below) a changed protected path is reported as
   `BOOTSTRAP_PROTECTED_PATHS` (informational) instead, so the execution verdict can be `PASS` while acceptance is
   `OWNER_ACCEPTANCE_REQUIRED` (exit 3).
2. **Clean build in an isolated environment** (fresh `HOME`/`TMPDIR`, fixed `PATH`), with the toolchain and SDK
   recorded. The gate selects the built executable itself and hashes it and the auxiliary `aipet` binary.
3. **Post-build checks (the test binary is not executed if any fails):** the resource bundles next to the
   executable match their source directories; every registration maps to a discovered `Type.method` test symbol in
   the binary (`xcrun nm` + `xcrun swift-demangle`); every discovered test method is registered; source and binary
   test-name counts agree; the build did not modify the candidate.
4. **Execution identity:** the gate launches the executable with a fresh nonce and an isolated environment and
   records the child pid. The ledger's start record must report that pid, the gate's own pid as parent, the
   selected executable path and the same executable hash.
5. **Evidence:** the JSONL ledger and stdout are strictly valid and agree test-by-test (below), the exit code
   matches the terminal record, the bound binaries, resource bundles and tracked tree are identical before and
   after the run, and no process in the test binary's process group outlived it.
6. **Accounting:** every required test executed and passed with at least one assertion.

## What it does not guarantee

- **Same-process forgery.** The tested process can read its nonce and ledger path, so malicious test code can
  forge records. The gate binds evidence to an execution; it does not authenticate the harness.
- **Trivially-true assertions.** A test whose assertions cannot fail is counted as executed. Only zero-assertion
  passes are detected.
- **Oracle correctness.** Passing tests do not prove that an oracle matches the product contract.
- **Sandboxing.** Pre-build checks decide what is evaluated; they are not a security boundary. Untrusted code
  runs only in the unprivileged `pull_request` job described below.
- **Reproducible builds.** Debug builds are not assumed to be bit-for-bit reproducible. The gate binds the
  artifact it actually executed; hashing the source tree alone does not prove every build input.
- **Changes reverted within the run.** Identities are compared before and after the run. A file that is changed
  and restored while the test process runs is not seen — the same trust class as same-process forgery.
- **Edited run records.** Nothing authenticates a recorded run. `revalidate` reports records that contradict each
  other or their own evidence, but a directory whose files were all edited consistently looks the same as a genuine
  one: every hash it checks comes from that directory. This is why it can never accept anything.
- **Escaped descendants.** The gate kills and flags (`LEFTOVER_PROCESSES`) any process left in the test binary's
  process group (the binary runs as a new session and process-group leader). A descendant that moves to another
  process group or session (`setpgid`, `setsid`) is outside that check; the containment boundary for untrusted
  code is the disposable CI runner.
- **Nested-type suites.** A suite must be a top-level type registered under its own name. Registering a nested type
  (`runSuite("Outer.Inner", …)`) is not supported and fails closed (`REGISTRATION_UNPARSED` or
  `SUITE_CLASS_MISMATCH`); unregistered test methods declared on nested types are still detected.
- **Source discovery** is a name-level cross-check; the binary symbol table is the primary discovery source.

## Test semantics

| Situation | Gate state |
|---|---|
| Required test fails | `FAIL` (`REQUIRED_FAILED`) |
| Required test throws `XCTSkip` | `INCOMPLETE` (`REQUIRED_SKIPPED`) — a skip is not an executed oracle |
| Required test passes with zero assertions | `INCOMPLETE` (`REQUIRED_VACUOUS`) |
| Required test never reached | `INCOMPLETE` (`REQUIRED_NOT_EXECUTED`) |
| Test registered in the base is missing, renamed or moved to another type | `FAIL`, stopped before the build |
| `test*()` method in the binary that is not registered | `FAIL` (`UNREGISTERED_DECLARED_TEST`), not executed |
| A process in the test binary's process group is still running when the binary exits | `INCOMPLETE` (`LEFTOVER_PROCESSES`) |
| Output line containing a skip word (`skip`, `skipped`, `skipping` in any case, `略過`, `跳過`) other than the harness's own result lines | `INCOMPLETE` (`IMPLICIT_SKIP_MARKER`) |
| Conditional test skipped for its declared precondition | shown as `CONDITIONAL_SKIPPED`, never counted as executed |

Required = every test registered in the trusted base's `main.swift` plus every test the candidate registers,
except the conditional entries in the policy. New tests must be registered in `main.swift`.

Use `throw XCTSkip("reason")` only when the environment cannot exercise the oracle; never return early silently.
The audited skip sites are:

| Test | Precondition | Disposition |
|---|---|---|
| `MonotonicMatrixTests.testMX16b_frozenIsolatedCopyEntryPoint` | `AIPET_MX_FROZEN_COPY_DIR` names an isolated frozen-data copy | **Conditional** (optional characterization); the gate never sets the variable |
| `MonotonicMatrixTests.testMX18_replacementFailureNoPartialSlice` | read-only directory is enforced (not root) | Required; skip is `INCOMPLETE` |
| `DiagnosticTests.testCLIDiagNoFilesystemMutation` | `.build/debug/aipet` exists (the gate builds it) | Required |
| `DataIntegrityTests` — `testUnreadableLedgerIsPoisonedNotEmpty`, `testAppendWriteFailureRollsBackMemory`, `testCASRefusesUnreconciledSnapshot`, `testCompactSkippedWhenRawUnreadable`, `testCompactRefusesUnreconciledSnapshot`, `testCASRefusesUnstattableLedgerPath`, `testListFilesFlagsIncompleteOnUnreadableSubtree`, `testStatFailurePreservesExistingLedgerFailClosed` | POSIX permission bits are enforced (not root) | Required |
| `InstallHookTests` — `testACLClearedOnCreatedFiles`, `testHookACLRepairedWhenPresent`, `testAlreadyInstalledHardlinkToHookRefused`, `testHookACLLookupErrorFailsClosed` | extended ACLs are enforced | Required |

## Evidence format (ledger record version 2)

The harness writes a ledger only when `AIPET_TEST_RESULTS` and `AIPET_TEST_NONCE` are set (the gate sets both);
otherwise output and behaviour are unchanged. The file is created with `O_EXCL` and mode `0600`. One JSON object
per line, every record carrying `v`, `kind`, `nonce` and `seq`:

- `start`: `pid`, `ppid`, `exe`, `exe_sha256`, `bench_env`
- `begin`: `suite`, `test`
- `result`: `suite`, `test`, `status` (`pass`/`fail`/`skip`), `assertions`, `failures`, and `skip_reason` exactly
  when `status` is `skip`
- `end`: `tests`, `assertions`, `failures`, `verdict` (`PASS`/`FAIL`)

Validation is strict: duplicate keys (including escaped spellings of the same key), unknown or missing keys,
booleans or strings where integers are required, any float, negative counts, invalid identifiers, a wrong
`nonce`, or a `seq` that differs from the line index make the run `INVALID`. Records must be exactly
`start, (begin, result)*, end`; records after `end`, a second `start` or `end`, or totals that do not equal the
per-test sums are `INVALID`. A truncated final line or a missing `end` is `INCOMPLETE`. On stdout there must be
exactly one summary line, preceded by the separator and followed by nothing; per-test stdout lines must match the
ledger results one-for-one.

## Verdicts and reason codes

Severity: `PASS` < `INCOMPLETE` < `FAIL` < `INVALID`. Every reason code has a fixed state in `REASON_STATE`;
informational codes do not affect the verdict. A code missing from the table is treated as `INVALID`
(fail closed), and a self-test checks that every code the gate can emit is classified.

## Exit status

Exit 0 has exactly one meaning, formal acceptance, and only `run` returns it:

| Exit | Command | Meaning |
|---|---|---|
| 0 | `run` | Acceptance verdict `PASS` |
| 1 | any | Not accepted; not consistent, or not a formal `PASS` record; expected rejection did not fire |
| 2 | any | Usage error |
| 3 | `run` | Execution `PASS`, but acceptance is the owner's decision (`OWNER_ACCEPTANCE_REQUIRED`, bootstrap) |
| 4 | `revalidate` | Consistent record of a formal run whose execution verdict was `PASS`. Diagnostic only |
| 5 | `nc-run` | The run was rejected by every pre-declared mechanism (`REJECTED_AS_EXPECTED`) |

A required status check that runs the gate therefore never turns green on evidence that still needs an owner
decision, on an old record, or on a negative control — provided the workflow that runs is the trusted one (see the
residual risk below).

## CI trust boundary

The `swift-tests` job runs the gate on every pull request and on pushes to `main`:

- **base-controlled (pull requests once the gate is on the base branch).** The gate script and policy are taken
  from the first parent of GitHub's test merge commit (the base branch tip) and run against the pull request's
  tree as data. A pull request that changes a protected path (the gate, the policy, the workflow or the harness)
  gets `PROTECTED_PATH_CHANGED` (`INCOMPLETE`) and is stopped before the build, so the base's gate never accepts
  a change to the rules it is checked by — as long as the workflow that runs is the base's (see the residual
  risk below). Removing or renaming a base-registered test is `FAIL` even if the pull request edits the policy.
- **bootstrap (the pull request that introduces the gate).** The base has no gate to run, so the gate necessarily
  comes from the candidate. The run is labelled `acceptance=OWNER_ACCEPTANCE_REQUIRED` and the gate exits 3, so
  the `swift-tests` check fails on that pull request even when every test passed: the run is evidence for review,
  not self-certification. Merging it is an explicit owner decision — the bootstrap acceptance — resting on
  pre-registered controls and independent review.
- **trusted-ref (pushes to `main`).** The pushed commit is the trusted reference.

A pull request that changes a build input (`Package.swift`, `Package.resolved`, `.swift-version`, `.swiftpm`,
`Scripts/swiftpm.sh`) is stopped before the build with `BUILD_INPUT_CHANGED` (`INCOMPLETE`) and produces no test
result: building evaluates manifest code and plugins the pull request controls, so such a change needs an owner
decision rather than an automatic pass.

The job uses a read-only token (`permissions: contents: read`), does not persist checkout credentials, uses no
secrets and does not use `pull_request_target`.

### What runs after the gate

The later steps of the job (gate self-tests, release tooling tests, signing pipeline tests) execute Python and shell
scripts from the candidate's tree. Each one requires `steps.gate.outputs.candidate_execution == 'authorized'`, which
the gate step writes only when the gate reports `candidate_scope: ACCEPTED`:

| Situation | `candidate_scope` | Later steps |
|---|---|---|
| Ordinary candidate: every scope check passed, the test binary ran, the tree is unchanged | `ACCEPTED` | Run |
| Bootstrap (the pull request that introduces the gate), same conditions | `ACCEPTED` | Run; the check stays red (exit 3) |
| The gate fails after authorized execution (failing, skipped or missing test, timeout, invalid evidence) | `ACCEPTED` | Run, so release and signing evidence is kept; the job fails |
| Scope rejected before the build, or before the test binary is executed | `REJECTED_BEFORE_BUILD`, `REJECTED_BEFORE_EXECUTION` | Skipped |
| The candidate tree changed while the tests ran | `REJECTED_AFTER_EXECUTION` | Skipped |
| Infrastructure failure or failed build: no scope decision was reached | `UNDETERMINED`, or no `GATE.json` | Skipped |
| The workflow is cancelled | any | Skipped |

So when the gate rejects a scope before execution, no program from the candidate's tree runs in this job. The rule
cannot contain code that has already run: once a test binary executes, the boundary is the disposable, unprivileged
runner. While the gate step prints recorded output it stops workflow-command processing, so that text written by the
tested process cannot act as a command. Other workflows (`pricing-validate`, `statusline-hook-tests`) are separate
unprivileged checks and do not depend on this decision.

**Residual risk:** for `pull_request` events GitHub runs the workflow file from the pull request itself, so a
pull request can edit `.github/workflows/swift-tests.yml` to bypass the base-controlled selection. Closing this
needs repository-level protection (for example a ruleset that requires owner review for changes under
`.github/workflows/`, `Scripts/verification/` and the harness, or a required workflow sourced from the default
branch). This change does not modify rulesets.

## Negative controls

`aipet_gate.py nc-run` is the only path with negative-control options (substituted binary, overridden nonce, injected
environment, stale results file, resource mutation after exit, forced timeout, reused build). Its output is always
`run_class=negative-control` and `acceptance=NOT_ACCEPTANCE`; it reports `REJECTED_AS_EXPECTED` only when the run is
non-PASS and every pre-declared rejection mechanism fired.

## Inspecting a recorded run

`aipet_gate.py revalidate --run-dir DIR --out NEW_DIR` answers one question: do the recorded files agree with each
other? It reads `GATE.json`, `run-manifest.json`, `results.jsonl`, `stdout.txt` and `stderr.txt` once each, hashes and
validates those same bytes, and writes `REVALIDATION.json` with `acceptance_verdict: NOT_ACCEPTANCE` in every case.

| `diagnostic_outcome` | Meaning |
|---|---|
| `CONSISTENT` | No contradiction found. The original verdict is reported next to it and may itself be non-PASS |
| `NOT_ESTABLISHED` | The records cannot show it: unsupported or missing schema, no containment proof, an evidence file the run did not produce, or a run that never executed the test binary |
| `INCONSISTENT` | At least one contradiction, malformed field, unknown reason code or hash mismatch, named in `findings` |

It cross-checks the two records (identities, reasons, verdicts, evidence hashes, exact key sets) and re-derives from
the evidence everything that follows from it: record validity, accounting, timeout, containment, binary drift and
resource drift. A condition that the evidence shows but the records omit is a finding, never a silent pass. It does
not re-check the pre-build scope, the build or test discovery, and it does not read `build.log` or `per-test.json`;
its output lists both sides under `inspection_scope`.

- **Schema.** Only records written by the same gate version (`aipet-gate-result/1` and `aipet-gate-manifest/1`) can be
  `CONSISTENT`. Older records stay readable for research and are `NOT_ESTABLISHED` at best.
- **Executable identity and platform.** The harness reports its own path through Foundation, which spells
  `/private/tmp/x` as `/tmp/x`. During the run the gate resolves that report on the execution host and records both
  spellings (`exe_report`). An inspection compares those recorded strings and never asks its own filesystem, so
  symlinks, mounts or missing files on the inspecting machine can neither hide nor invent a difference. Records are
  therefore portable, but the recorded resolution is a claim by the execution host. The gate itself runs on macOS.
- **Research copies.** `--research-control` lets `--results` or `--stdout` replace an evidence file to exercise the
  validator. Such an inspection never exits 4.

## Running locally

```sh
git worktree add --detach /tmp/cand HEAD            # a clean checkout without .build
mkdir /tmp/base && git archive origin/main | tar -x -C /tmp/base
python3 -I -B /tmp/cand/Scripts/verification/aipet_gate.py run \
  --candidate /tmp/cand --base-tree /tmp/base --base-label "$(git rev-parse origin/main)" \
  --policy /tmp/base/Scripts/verification/policy.json --trust-mode base-controlled \
  --builder swiftpm-wrapper --out /tmp/gate-out --work /tmp/gate-work
python3 -I -B Scripts/verification/test_aipet_gate.py   # validator-level controls
```

Use `--builder swiftpm-wrapper` on machines that need `Scripts/swiftpm.sh`; CI uses `--builder swift`. For
`base-controlled`, run the base's copy of `aipet_gate.py`. A local PASS is developer evidence, not acceptance. The
plain developer loop (`Scripts/swiftpm.sh run usagecore-tests`) is unchanged.

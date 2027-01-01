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
   inputs and protected paths are recorded by git exactly as in the trusted base (both lists are under *Trust inputs*),
   every registration is attributable, each suite runs methods of its own type, and every test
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
5. **Evidence:** the ledger, stdout and stderr files exist and are readable after the run (a missing one is
   `EVIDENCE_MISSING`, whatever the test counters say), the JSONL ledger and stdout are strictly valid and agree
   test-by-test (below), the exit code matches the terminal record, the bound binaries, resource bundles and tracked
   tree are identical before and after the run, and no process in the test binary's process group outlived it.
6. **Accounting:** every required test executed and passed with at least one assertion.

## What it does not guarantee

- **Same-process forgery.** The tested process can read its nonce and ledger path, so malicious test code can
  forge records. The gate binds evidence to an execution; it does not authenticate the harness.
- **Trivially-true assertions.** A test whose assertions cannot fail is counted as executed. Only zero-assertion
  passes are detected.
- **Oracle correctness.** Passing tests do not prove that an oracle matches the product contract.
- **Sandboxing.** Pre-build checks decide what this job evaluates; they are not a security boundary. Untrusted code runs in
  the unprivileged `pull_request` jobs described below, and a rejection here does not stop the other ones.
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

## Trust inputs

A pull request that adds, changes, renames or deletes anything in this table is stopped before the build and needs an owner
decision. The lists are `protected_paths` and `build_inputs` in the trusted base's `policy.json`. The reason names the changed
entries, at most 40 of them, followed by `…(truncated)` if there are more; the rejection does not depend on how many are named.

| Area | Paths | Reason |
|---|---|---|
| Workflow definitions, local actions, `CODEOWNERS`, templates | `.github/` | `PROTECTED_PATH_CHANGED` |
| The gate, its policy and its self-tests | `Scripts/verification/` | `PROTECTED_PATH_CHANGED` |
| The test harness | `Sources/usagecore-tests/TestHarness.swift` | `PROTECTED_PATH_CHANGED` |
| Git attributes that apply to these files | `.gitattributes`, `Scripts/.gitattributes`, `Sources/.gitattributes`, `Sources/usagecore-tests/.gitattributes` | `PROTECTED_PATH_CHANGED` |
| Build inputs | `Package.swift`, `Package@swift-*.swift`, `Package.resolved`, `.swift-version`, `.swiftpm/`, `Scripts/swiftpm.sh` | `BUILD_INPUT_CHANGED` |
| Registrations of existing tests | `Sources/usagecore-tests/main.swift` (compared test by test, not byte by byte) | `REQUIRED_NOT_REGISTERED`, `TEST_IDENTITY_CHANGED` |

The comparison uses what git records for the two commits, never a lookup on a filesystem: exact path, entry type, file mode and
object id of every entry at or below a listed path, or in the place of one of its parent directories. The usual macOS volumes
find `Scripts/verification` under `Scripts/Verification` and other spellings too, so a comparison through the volume would not
see such a rename. Here it is a removal and an addition, and an entry whose path equals a listed one except for case or Unicode
normalization concerns the listed path as well, also when the original is still there.

`Package@swift-*.swift` is listed because SwiftPM prefers such a file over `Package.swift`: without it, a pull request could
replace the manifest without touching it. Git attributes are listed because they decide how recorded content is written into a
checkout or an archive, so with them the files that SwiftPM and the later steps read could differ from what was compared.

Not in the table, on purpose: test bodies and product sources (a weakened assertion is not detected), and the release and
signing scripts that the later steps of the job run after the scope was accepted. The gate also relies on the runner's own
`python3`, `git` and Xcode tools, which no pull request controls.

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

The `swift-tests` job runs the gate on every pull request that targets `main` and on pushes to `main` that touch a path listed
in the workflow. Pull requests against other branches are not checked: the gate and policy come from the target branch, while
the check is attached to the head commit, so an older rule set on another branch could otherwise report the same check for the
same commit. After retargeting a pull request to `main`, push or reopen it to start the check.

- **base-controlled (every pull request except the one below).** The gate script and policy are read as git objects, at their
  exact paths, from the first parent of GitHub's test merge commit (the base branch tip) and run against the pull request's
  tree as data. If either cannot be read there, because it was deleted, renamed (also by case only) or git failed, the step
  fails. Nothing from the pull request takes its place: a base that lost its gate is not a bootstrap. A pull request that
  changes a protected path gets `PROTECTED_PATH_CHANGED` (`INCOMPLETE`) and is stopped before the build, so the base's gate
  never accepts a change to the rules it is checked by — as long as the workflow that runs is the base's (see the residual
  risk below). Removing or renaming a base-registered test is `FAIL` even if the pull request edits the policy.
- **bootstrap (the pull request that introduces the gate).** This is one explicit transition, not a fallback: the workflow names
  the only base commit it applies to, `389928bf1088f5abfd72824f33eb0613885a35c1`, the last state of `main` without a gate. Once that
  pull request is merged, `main` has moved on and no new run can reach the mode; a revert is a new commit and does not bring it
  back, and re-running an old job repeats its old commits, so it stays red. If `main` moves before the merge, the commit has to be
  named again. The base has no gate to run, so the gate necessarily comes from the candidate. The run is labelled `acceptance=OWNER_ACCEPTANCE_REQUIRED` and the gate exits 3, so
  the `swift-tests` check fails on that pull request even when every test passed: the run is evidence for review,
  not self-certification. Merging it is an explicit owner decision — the bootstrap acceptance — resting on
  pre-registered controls and independent review. In this mode the gate is itself a program from the candidate, so none of
  the guarantees below hold against a hostile gate: it could skip every check, write the output that authorizes the later
  steps, start other programs, or report success. No step inside the same job can repair that.
- **trusted-ref (pushes to `main`).** The pushed commit is the trusted reference.

A pull request that changes a build input is stopped before the build with `BUILD_INPUT_CHANGED` (`INCOMPLETE`) and
produces no test result: building evaluates manifest code and plugins the pull request controls, so such a change needs an
owner decision rather than an automatic pass.

The job uses a read-only token (`permissions: contents: read`), does not persist checkout credentials, uses no
secrets and does not use `pull_request_target`.

### What runs after the gate

The later steps of the job (gate self-tests, release tooling tests, signing pipeline tests) execute Python and shell
scripts from the candidate's tree. Each one requires `steps.gate.outputs.candidate_execution == 'authorized'`, which
the gate step writes only when this run of the gate printed `candidate_scope=ACCEPTED`. Without that the step itself fails too,
so a green check never hides skipped steps. The step does not read the scope from `GATE.json`: the tested process can write to the
output directory, so a file there may not be the gate's.

| Situation | `candidate_scope` | Later steps |
|---|---|---|
| Ordinary candidate: every scope check passed, the test binary ran, the tree is unchanged | `ACCEPTED` | Run |
| Bootstrap (the pull request that introduces the gate), same conditions | `ACCEPTED` | Run; the check stays red (exit 3) |
| The gate fails after authorized execution (failing, skipped or missing test, timeout, invalid or missing evidence) | `ACCEPTED` | Run, so release and signing evidence is kept; the job fails |
| Scope rejected before the build, or before the test binary is executed | `REJECTED_BEFORE_BUILD`, `REJECTED_BEFORE_EXECUTION` | Skipped |
| The candidate tree changed while the tests ran | `REJECTED_AFTER_EXECUTION` | Skipped |
| Infrastructure failure before, during or after the run (no toolchain, unreadable base, an error inside the gate), or a failed build: no scope decision was completed | `UNDETERMINED`, or no result | Skipped |
| The workflow is cancelled | any | Skipped |

So when a base-controlled gate rejects a scope before the build, no program from the candidate's tree runs in this job.
When it rejects before execution, the candidate was built, but neither its test binary nor a later step runs. This does not
hold in bootstrap mode, where the gate is the candidate's own program. The rule also cannot contain code that has already
run: once a test binary executes, the boundary is the disposable, unprivileged runner. A hostile test process runs as the
runner's user and can, for example, write the step's output file itself. While the gate step prints recorded
output it stops workflow-command processing, so that text written by the tested process cannot act as a command.

### Other workflows are separate execution routes

The gate decides about its own job only. A rejected pull request can still start another `pull_request` workflow whose path
filter it matches, and that workflow runs scripts from the pull request:

| Workflow | Runs from the pull request | Build step in the workflow file | Credentials |
|---|---|---|---|
| `statusline-hook-tests` | the hook and its shell tests | None | Read-only token, not persisted, no secrets |
| `pricing-validate` | its copy of the price-list validator | None | Read-only token, not persisted, no secrets |
| `pricing-lifecycle-tests` | the regression script of the price-refresh workflow | None | Read-only token, not persisted, no secrets |

These scripts belong to the pull request. They can do whatever the runner's user can: on a macOS runner they
can build and run the package themselves, also when the gate stopped the same change to `Package.swift`, and their check can still
be green. So "no build step" describes the workflow file, not what happens. A self-test checks the last two columns; no check of
the file could promise more. Rejection by this gate is therefore not a repository-wide guarantee that no code from the pull
request is built or run. That needs an acceptance workflow controlled by `main`, which does not exist yet.

**Residual risk:** for `pull_request` events GitHub runs the workflow file from the pull request itself, so a
pull request can edit `.github/workflows/swift-tests.yml`, or add another workflow with a job of the same name, and bypass
all of the above. The path lists cannot prevent that, because the edited workflow decides whether they are used. Closing
this needs repository-level protection, for example a ruleset that requires owner review for changes to the trust inputs.
Required workflows sourced from another ref are not an option here: GitHub offers them to organizations, and this
repository belongs to a personal account. This change does not modify rulesets.

**Old results stay valid.** GitHub attaches a check to a head commit, and this repository does not require a branch to be up to
date with `main` before merging. A check that turned green before the gate, or a newer version of it, reached `main`, or before
`main` moved, therefore stays green. Push to the pull request or reopen it, and use the new result.

## Negative controls

`aipet_gate.py nc-run` is the only path with negative-control options (substituted binary, overridden nonce, injected
environment, stale results file, resource mutation after exit, forced timeout, reused build). Its output is always
`run_class=negative-control` and `acceptance=NOT_ACCEPTANCE`; it reports `REJECTED_AS_EXPECTED` only when the run is
non-PASS and every pre-declared rejection mechanism fired.

## Inspecting a recorded run

`aipet_gate.py revalidate --run-dir DIR --out NEW_DIR` answers one question: do the recorded files agree with each
other? It reads `GATE.json`, `run-manifest.json`, `results.jsonl`, `stdout.txt` and `stderr.txt` once each, hashes and
validates those same bytes (each file up to 4 MiB plus one byte; a longer `GATE.json` or `run-manifest.json` is
`ORIGINAL_EVIDENCE_INVALID`, a longer evidence file is hashed by that prefix, and no policy limit may exceed 4 MiB, so a
longer ledger or stdout is still rejected as oversized; `run` and `nc-run` never write a longer `run-manifest.json` as a
passing record: they add `GATE_INTERNAL_ERROR`, so the run is `INVALID`), and writes `REVALIDATION.json` with `acceptance_verdict: NOT_ACCEPTANCE` in every case.

| `diagnostic_outcome` | Meaning |
|---|---|
| `CONSISTENT` | Every step under `inspection_scope.checked` ran and found no contradiction; `not_run` is empty. The original verdict is reported next to it and may itself be non-PASS |
| `NOT_ESTABLISHED` | The records cannot show it: unsupported or missing schema, no containment proof, an evidence file the run did not produce, or a run that never executed the test binary |
| `INCONSISTENT` | At least one contradiction, malformed or missing field, unknown reason code or hash mismatch, named in `findings` |

What it compares:

- **The two records with each other:** identities, reasons, verdicts, candidate scope, evidence hashes, exact key sets.
- **The recorded facts with each other:** `run` acts on every fact it records, so some combinations cannot occur. A test
  binary that was executed although the build failed or never ran, an unchanged-tree flag that is missing, or a run that
  never executed anything and gives no reason for it, is `RECORDED_FACTS_CONTRADICT`.
- **The recorded reasons with what they must follow from, in both directions.** Reasons and their details are re-derived
  from the evidence and the recorded facts. A reason that follows but is missing, and a reason that is recorded but does not
  follow, are both `REASONS_NOT_REPRODUCED`. So a record that says the candidate tree changed cannot carry a `PASS`.

`reason_basis` in the output separates what a reason rests on:

| Key | Meaning |
|---|---|
| `evidence` | Follows from the ledger and stdout bytes, read against the recorded expectations |
| `recorded_facts` | Follows from something the gate observed and wrote down (timeout, leftover process, drift, changed tree, bootstrap mode). Nothing in the directory shows that the observation was made |
| `unconfirmed_claims` | Recorded, but nothing in the directory can confirm it. In a consistent record of an executed run this can only be `GATE_INTERNAL_ERROR` or, in bootstrap mode, `BOOTSTRAP_PROTECTED_PATHS`. For a run that never executed the test binary it is every reason |

`inspection_scope` lists the steps that ran for this record, the steps that did not run, and what is never checked: who wrote
the files, whether the recorded facts were really observed, whether the candidate, base, gate and policy identities are the
right ones, the pre-build scope, build inputs and test discovery, which tests were required or conditional, descriptive fields
such as `env_keys` and `toolchain`, and `build.log` and `per-test.json`. A self-test changes every recorded value in turn and
fails if one of them is neither checked nor on that list. A run
that never executed the test binary has no evidence to inspect and is reported that way.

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
BASE="$(git rev-parse origin/main)"; mkdir /tmp/gate
for f in aipet_gate.py policy.json; do git cat-file blob "$BASE:Scripts/verification/$f" > /tmp/gate/$f; done
python3 -I -B /tmp/gate/aipet_gate.py run --candidate /tmp/cand --base "$BASE" --policy /tmp/gate/policy.json \
  --trust-mode base-controlled --builder swiftpm-wrapper --out /tmp/gate-out --work /tmp/gate-work
python3 -I -B Scripts/verification/test_aipet_gate.py   # validator-level controls
```

Use `--builder swiftpm-wrapper` on machines that need `Scripts/swiftpm.sh`; CI uses `--builder swift`. `--base` takes the full id
of a commit that the candidate's repository has. For `base-controlled`, run the base's copy of `aipet_gate.py`. A local PASS is developer evidence, not acceptance. The
plain developer loop (`Scripts/swiftpm.sh run usagecore-tests`) is unchanged.

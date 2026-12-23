# Required-test verification gate

This is the normative contract for how CI decides that the `usagecore-tests` suite passed.
Implementation: `Scripts/verification/aipet_gate.py` (Python 3.9+ stdlib only). Policy:
`Scripts/verification/policy.json`. Validator-level controls: `Scripts/verification/test_aipet_gate.py`.

The suite is a custom XCTest-shaped harness (`Sources/usagecore-tests/TestHarness.swift`): tests are
registered by hand in `Sources/usagecore-tests/main.swift`. An exit code of 0 alone never proved that every
test ran, so the gate checks the run itself.

## What a gate PASS means

A `run` verdict of `PASS` means all of the following were checked by the gate for one execution:

1. **Pre-build scope (nothing candidate-controlled runs before these):** the candidate is a clean git checkout
   (no modified, untracked or ignored files, no `.build`), has no tracked symlinks or submodules, and its build
   inputs (`Package.swift`, `Package.resolved`, `.swift-version`, `.swiftpm`, `Scripts/swiftpm.sh`) are
   byte-identical to the trusted base. Otherwise the gate stops before building.
2. **Clean build in an isolated environment** (fresh `HOME`/`TMPDIR`, fixed `PATH`), with the toolchain and SDK
   recorded. The gate selects the built executable itself and hashes it and the auxiliary `aipet` binary.
3. **Runtime resources:** the resource bundles next to the executable match their source directories before the
   run and are unchanged after it.
4. **Test identity:** every registration maps to a discovered `Type.method` test symbol in the binary
   (`xcrun nm` + `xcrun swift-demangle`), every discovered test method is registered, source and binary test-name
   counts agree, each suite runs methods of its own type, and every test registered in the trusted base is still
   registered with the same declaring type and method.
5. **Execution identity:** the gate launches the executable with a fresh nonce and an isolated environment and
   records the child pid. The ledger's start record must report that pid, the gate's own pid as parent, the
   selected executable path and the same executable hash.
6. **Evidence:** the JSONL ledger and stdout are strictly valid and agree test-by-test (below), the exit code
   matches the terminal record, and no bound binary, resource bundle or tracked file changed during the run.
7. **Accounting:** every required test executed and passed with at least one assertion.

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
- **Source discovery** is a name-level cross-check; the binary symbol table is the primary discovery source.

## Test semantics

| Situation | Gate state |
|---|---|
| Required test fails | `FAIL` (`REQUIRED_FAILED`) |
| Required test throws `XCTSkip` | `INCOMPLETE` (`REQUIRED_SKIPPED`) — a skip is not an executed oracle |
| Required test passes with zero assertions | `INCOMPLETE` (`REQUIRED_VACUOUS`) |
| Required test never reached | `INCOMPLETE` (`REQUIRED_NOT_EXECUTED`) |
| Test registered in the base is missing, renamed or moved to another type | `FAIL` |
| `test*()` method in the binary that is not registered | `FAIL` (`UNREGISTERED_DECLARED_TEST`) |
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

## CI trust boundary

The `swift-tests` job runs the gate on every pull request and on pushes to `main`:

- **base-controlled (pull requests once the gate is on the base branch).** The gate script and policy are taken
  from the first parent of GitHub's test merge commit (the base branch tip) and run against the pull request's
  tree as data. A pull request that changes a protected path (the gate, the policy, the workflow or the harness)
  gets `PROTECTED_PATH_CHANGED` (`INCOMPLETE`): it cannot approve its own change to the rules it is checked by.
  Removing or renaming a base-registered test is `FAIL` even if the pull request edits the policy.
- **bootstrap (the pull request that introduces the gate).** The base has no gate to run, so the gate necessarily
  comes from the candidate. The run is labelled `acceptance=OWNER_ACCEPTANCE_REQUIRED`: it is evidence for
  review, not self-certification. Acceptance of the first gate rests on pre-registered controls, independent
  review and the owner's merge decision.
- **trusted-ref (pushes to `main`).** The pushed commit is the trusted reference.

A pull request that changes a build input (`Package.swift`, `Package.resolved`, `.swift-version`, `.swiftpm`,
`Scripts/swiftpm.sh`) is stopped before the build with `BUILD_INPUT_CHANGED` (`INCOMPLETE`) and produces no test
result: building evaluates manifest code and plugins the pull request controls, so such a change needs an owner
decision rather than an automatic pass.

The job uses a read-only token (`permissions: contents: read`), does not persist checkout credentials, uses no
secrets and does not use `pull_request_target`.

**Residual risk:** for `pull_request` events GitHub runs the workflow file from the pull request itself, so a
pull request can edit `.github/workflows/swift-tests.yml` to bypass the base-controlled selection. Closing this
needs repository-level protection (for example a ruleset that requires owner review for changes under
`.github/workflows/`, `Scripts/verification/` and the harness, or a required workflow sourced from the default
branch). This change does not modify rulesets.

## Negative controls and revalidation

- `aipet_gate.py nc-run` is the only path with negative-control options (substituted binary, overridden nonce,
  injected environment, stale results file, resource mutation after exit, forced timeout, reused build). Its
  output is always `run_class=negative-control` and `acceptance=NOT_ACCEPTANCE`; it reports
  `REJECTED_AS_EXPECTED` only when the run is non-PASS and every pre-declared rejection mechanism fired.
- `aipet_gate.py revalidate` re-checks a recorded run's evidence. It reports the original execution verdict, the
  revalidation verdict and its explicit scope separately, and the final verdict is never better than the
  original. Substituted evidence copies require `--research-control` and are always `NOT_ACCEPTANCE`.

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
`base-controlled`, run the base's copy of `aipet_gate.py`. The plain developer loop
(`Scripts/swiftpm.sh run usagecore-tests`) is unchanged.

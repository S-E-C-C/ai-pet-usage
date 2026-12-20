# Shared PROCEED/FIX parser for the precommit gate + fixtures. Strict allowlist, fails closed.
# Reviewers are told to put exactly `PROCEED` or `FIX` on the first line.
#   1. The verdict line is the first line that mentions "proceed" or "fix" (any case). Lines before it
#      mention neither and are tolerated as preamble ("I'll read the brief...").
#   2. proceed requires that line to be exactly uppercase PROCEED, optionally wrapped in * _ ` and
#      followed by a period (BOM, CR and surrounding spaces ignored). Anything else on it — labels,
#      checkboxes, quotes, emoji, ~, lowercase, "DO NOT", "with nits" — is fix.
#   3. Any line anywhere blocks if it has an uppercase FIX/FIXES token, starts or ends with fix/fixes
#      (any case) after stripping non-letters and a checked box "[x]", or has a verdict-type label (verdict, decision, status,
#      result, reflection, recommendation, conclusion, outcome, assessment), optionally then "is",
#      followed by fix/fixes (any case) — so a later
#      "Final verdict: Fix — blocking" or "My final verdict is Fix" wins.
#   4. Everything else (empty output, no verdict line) is fix; the gate also maps empty output to fix.
# Known limits (threat model: cooperating reviewers with sloppy formatting, not adversarial prose):
#   - a verdict split across lines ("DO NOT" / "PROCEED") is not caught;
#   - a FIX review that opens with an exact PROCEED line and never says fix in a blocking form is not caught.
# Measured 2026-12-20 on 45 real reviewer outputs: every FIX review blocks; 1 of ~17 PROCEED reviews
# blocks (it discussed this parser), which costs a re-run, never a bypass.
parse_verdict() {
  LC_ALL=C awk '
    {
      raw = $0
      if (NR == 1) sub(/^\357\273\277/, "", raw)
      sub(/\r$/, "", raw)
      if (raw ~ /(^|[^A-Za-z])FIX(ES)?([^A-Za-z]|$)/) block = 1
      l = tolower(raw)
      sub(/^[^a-z]+/, "", l)
      sub(/^x\][^a-z]*/, "", l)
      sub(/[^a-z]+$/, "", l)
      if (l ~ /^fix(es)?([^a-z]|$)/ || l ~ /(^|[^a-z])fix(es)?$/) block = 1
      if (l ~ /(^|[^a-z])(verdict|decision|status|result|reflection|recommendation|conclusion|outcome|assessment)([^a-z]+is)?[^a-z]+fix(es)?([^a-z]|$)/) block = 1
      if (seen) next
      if (l ~ /(^|[^a-z])(proceed|fix)([^a-z]|$)/) {
        seen = 1
        t = raw
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", t)
        if (t ~ /^[*_`]*PROCEED[*_`]*\.?$/) proceed = 1
      }
    }
    END {
      print (!block && proceed) ? "proceed" : "fix"
    }
  '
}

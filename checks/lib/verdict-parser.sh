# Shared standalone-line PROCEED/FIX parser for precommit gate + fixtures.
parse_verdict() {
  awk '
    {
      line = $0
      gsub(/\r$/, "", line)
      gsub(/^[[:space:]]+/, "", line)
      gsub(/[[:space:]]+$/, "", line)
      sub(/\.$/, "", line)
      if (line == "") next
      l = tolower(line)
      if (l == "proceed" || l == "fix") {
        if (seen != "" && seen != l) conflict = 1
        seen = l
      }
    }
    END {
      print (!conflict && seen == "proceed") ? "proceed" : "fix"
    }
  '
}
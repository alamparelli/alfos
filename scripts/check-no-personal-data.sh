#!/usr/bin/env bash
# Guard against personal data (names, emails, hosts, home paths) leaking into the repo.
#
#   scripts/check-no-personal-data.sh              scan tracked + untracked files
#   scripts/check-no-personal-data.sh --self-test  prove the guard catches the fixture
#   scripts/check-no-personal-data.sh --help
#
# Exit codes: 0 clean (prints CLEAN), 1 non-allowlisted hit found.
set -euo pipefail

# Allowlist: "file:fragment". A hit is allowed only when its file path equals
# `file` AND the matching line contains `fragment` (literal substring).
ALLOWLIST=(
  "Sources/AlfosCore/MailAccounts.swift:@gmail.com"
  "Tests/AlfosCoreTests/MCPConfigWriterTests.swift:/Users/me"
  "Sources/AlfosCore/Automations/LooperStore.swift:eu.lamparelli.looper"
  "Tests/AlfosCoreTests/LaunchdLabelTests.swift:eu.lamparelli.looper"
  "THIRD_PARTY_NOTICES.md:@gmail.com"
  "Sources/AlfosApp/Resources/THIRD_PARTY_NOTICES.md:@gmail.com"
)

# Built-in generic pattern (safe to publish): home paths, any email address,
# private IPv4 ranges. Matched case-insensitively. Owner-specific fragments live
# in the untracked, gitignored scripts/personal-patterns.txt (one extended-regex
# fragment per line); when present they are joined with `|` and appended. This
# script is excluded from the scan by pathspec (see SELF below).
PATTERN='/Users/[a-z]+|[A-Za-z0-9._%+-]+@[A-Za-z][A-Za-z0-9.-]*\.[a-z]{2,}|192\.168\.|10\.[0-9]+\.'
# Reserved or obviously synthetic mail domains used in docs and fixtures. A line
# is ignored when, once these addresses are removed, nothing else matches.
SYNTHETIC_EMAIL='[A-Za-z0-9._%+-]+@(([a-z0-9-]+\.)*example\.(com|org|net)|ex\.com|x\.com|corp\.com)([^A-Za-z0-9-]|$)'
PERSONAL_FILE="scripts/personal-patterns.txt"
SKIP_SYNTHETIC=0  # set by --self-test: the fixture uses a synthetic address on purpose

SELF="scripts/check-no-personal-data.sh"
FIXTURE="scripts/fixtures/personal-data-fixture.txt"

usage() {
  cat <<USAGE
Usage: $0 [--self-test | --help]

Scans the repository (tracked and untracked files, docs included) for personal
data patterns. Binary files, *.png, scripts/fixtures/ and this script itself
are excluded. If scripts/personal-patterns.txt exists (untracked), its
fragments extend the pattern. Hits matching the in-script ALLOWLIST are ignored.

  --self-test  run the same logic on the fixture only; prints SELF-TEST OK
               (exit 0) when the fixture is caught, SELF-TEST FAILED (exit 1)
               otherwise
  --help       show this help
USAGE
}

# Prints each non-allowlisted hit as "file:line: text" on stdout.
# Reads raw `git grep -n` output ("file:line:text") on stdin.
filter_hits() {
  local raw file rest lineno text entry afile afrag allowed
  while IFS= read -r raw; do
    file=${raw%%:*}
    rest=${raw#*:}
    lineno=${rest%%:*}
    text=${rest#*:}
    allowed=0
    for entry in "${ALLOWLIST[@]}"; do
      afile=${entry%%:*}
      afrag=${entry#*:}
      if [[ "$file" == "$afile" && "$text" == *"$afrag"* ]]; then
        allowed=1
        break
      fi
    done
    if [[ $allowed -eq 0 && $SKIP_SYNTHETIC -eq 0 ]]; then
      local stripped
      stripped=$(printf '%s' "$text" | sed -E "s/$SYNTHETIC_EMAIL/\\4/gI")
      printf '%s' "$stripped" | grep -q -i -E "$PATTERN" || allowed=1
    fi
    if [[ $allowed -eq 0 ]]; then
      printf '%s:%s: %s\n' "$file" "$lineno" "$text"
    fi
  done
}

run_scan() {
  # grep exits 1 on no match: tolerate it.
  git grep -n -I -i --untracked -E "$PATTERN" -- . ':!*.png' ':!scripts/fixtures/*' ":!$SELF" || true
}

run_fixture() {
  git grep -n -I -i --untracked -E "$PATTERN" -- "$FIXTURE" || true
}

main() {
  local mode=${1:-scan}
  case "$mode" in
    --help|-h) usage; return 0 ;;
    --self-test|scan) ;;
    *) usage >&2; return 2 ;;
  esac

  cd "$(git rev-parse --show-toplevel)"

  if [[ -f "$PERSONAL_FILE" ]]; then
    local extra
    extra=$(grep -v '^[[:space:]]*$' "$PERSONAL_FILE" | paste -sd'|' -)
    [[ -n "$extra" ]] && PATTERN="$PATTERN|$extra"
  fi

  local hits
  if [[ "$mode" == "--self-test" ]]; then
    SKIP_SYNTHETIC=1
    hits=$(run_fixture | filter_hits)
    # The fixture holds an email and a home path: both must be reported.
    if [[ "$hits" == *"someone@example.com"* && "$hits" == *"/Users/someone/"* ]]; then
      echo "SELF-TEST OK"
      return 0
    fi
    echo "SELF-TEST FAILED"
    return 1
  fi

  hits=$(run_scan | filter_hits)
  if [[ -n "$hits" ]]; then
    printf '%s\n' "$hits"
    printf 'FOUND %s non-allowlisted hit(s)\n' "$(printf '%s\n' "$hits" | wc -l | tr -d ' ')"
    return 1
  fi
  echo "CLEAN"
}

main "$@"

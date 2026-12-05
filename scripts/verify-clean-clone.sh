#!/usr/bin/env bash
# Verify that a fresh clone of the repository builds, tests and bundles cleanly.
#
#   scripts/verify-clean-clone.sh [branch|url] [--skip-dash] [--skip-personal]
#   scripts/verify-clean-clone.sh --help
#
# The clone only contains committed state, which is the point: uncommitted or
# ignored local files cannot hide a broken checkout. The work directory is left
# behind (its path is printed) so failures can be inspected.
set -euo pipefail

EXPECTED_TOOLS=62
MIN_TESTS=100
EXPECTED_USAGE_DESCRIPTIONS=4

SKIP_DASH=0
SKIP_PERSONAL=0
SOURCE_ARG=""

usage() {
  cat <<USAGE
Usage: $0 [branch|url] [--skip-dash] [--skip-personal]

Clones the repository into a fresh temporary directory and runs, in order:
  1. swift build -c release
  2. scripts/test.sh (at least $MIN_TESTS tests must run)
  3. xcodebuild -scheme Alfos -configuration Debug build (unsigned)
  4. scripts/check-no-personal-data.sh
  5. alfos tools prints exactly $EXPECTED_TOOLS tools
  6. no long dashes in tracked files
  7. app bundle has Assets.car, AppIcon.icns, PrivacyInfo.xcprivacy and
     $EXPECTED_USAGE_DESCRIPTIONS UsageDescription keys in Info.plist

Arguments:
  branch|url        Branch of the local repo this script lives in (default: its
                    current branch), or a git URL (contains :// or git@) whose
                    default branch is cloned.

Flags:
  --skip-dash       Do not fail on long dashes in tracked files, print the
                    number of offending files instead.
  --skip-personal   TEMPORARY: do not fail on personal data hits, print the hit
                    count instead. Drop once the docs lane is merged.
  --help, -h        Show this help.

Prints VERIFY-OK and the work directory on success. On the first failing step
prints "VERIFY-FAILED: <step>" and exits 1.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --skip-dash) SKIP_DASH=1 ;;
    --skip-personal) SKIP_PERSONAL=1 ;;
    -*) echo "Unknown flag: $1" >&2; usage >&2; exit 2 ;;
    *)
      if [[ -n "$SOURCE_ARG" ]]; then
        echo "Only one branch or url is accepted" >&2
        exit 2
      fi
      SOURCE_ARG="$1"
      ;;
  esac
  shift
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel)"

WORK="$(mktemp -d)"
CLONE="$WORK/alfos"

run_step() {
  local name=$1
  shift
  echo "==> $name"
  if ! "$@"; then
    echo "VERIFY-FAILED: $name"
    echo "Work dir: $WORK"
    exit 1
  fi
}

# Prints the last lines of a log to help diagnose a failed step.
show_log_tail() {
  echo "--- last lines of $1 ---"
  tail -n 30 "$1"
}

step_clone() {
  if [[ "$SOURCE_ARG" == *"://"* || "$SOURCE_ARG" == git@* ]]; then
    git clone --quiet --single-branch "$SOURCE_ARG" "$CLONE" || return 1
  else
    local branch=${SOURCE_ARG:-$(git -C "$REPO_ROOT" branch --show-current)}
    if [[ -z "$branch" ]]; then
      echo "Detached HEAD: pass a branch name explicitly" >&2
      return 1
    fi
    git clone --quiet --branch "$branch" --single-branch "$REPO_ROOT" "$CLONE" || return 1
  fi
  echo "Cloned $(git -C "$CLONE" rev-parse --short HEAD) into $CLONE"
}

step_release_build() {
  local log="$WORK/swift-build.log"
  (cd "$CLONE" && swift build -c release) >"$log" 2>&1 || { show_log_tail "$log"; return 1; }
}

step_tests() {
  local log="$WORK/test.log" line count
  (cd "$CLONE" && scripts/test.sh) >"$log" 2>&1 || { show_log_tail "$log"; return 1; }
  line=$(grep -E 'Executed [0-9]+ tests' "$log" | tail -n 1 || true)
  echo "$line"
  count=$(sed -E 's/.*Executed ([0-9]+) tests.*/\1/' <<<"$line")
  if ! [[ "$count" =~ ^[0-9]+$ ]]; then
    echo "Could not find the executed test count" >&2
    return 1
  fi
  if [[ "$count" -lt "$MIN_TESTS" ]]; then
    echo "Only $count tests executed, expected at least $MIN_TESTS" >&2
    return 1
  fi
}

step_xcodebuild() {
  local log="$WORK/xcodebuild.log"
  (cd "$CLONE" && xcodebuild -scheme Alfos -configuration Debug build \
    CODE_SIGNING_ALLOWED=NO -quiet -derivedDataPath "$WORK/dd") >"$log" 2>&1 \
    || { show_log_tail "$log"; return 1; }
}

step_personal_data() {
  local out hits
  out=$(cd "$CLONE" && scripts/check-no-personal-data.sh) && return 0
  hits=$(printf '%s\n' "$out" | grep -c -E '^[^ ]+:[0-9]+: ' || true)
  if [[ "$SKIP_PERSONAL" -eq 1 ]]; then
    echo "Skipped (--skip-personal): $hits personal data hit(s)"
    return 0
  fi
  printf '%s\n' "$out" | head -n 20
  return 1
}

step_tool_count() {
  local home count
  home=$(mktemp -d "$WORK/home.XXXXXX")
  count=$(cd "$CLONE" && ALFOS_HOME="$home" .build/release/alfos tools | wc -l | tr -d ' ') || return 1
  echo "Tools: $count"
  if [[ "$count" -ne "$EXPECTED_TOOLS" ]]; then
    echo "Expected $EXPECTED_TOOLS tools" >&2
    return 1
  fi
}

step_dash_check() {
  local files count
  files=$(cd "$CLONE" && git ls-files -z \
    | LC_ALL=C xargs -0 grep -l -I -E $'\xe2\x80\x94|\xe2\x80\x93' 2>/dev/null || true)
  if [[ -z "$files" ]]; then
    count=0
  else
    count=$(printf '%s\n' "$files" | wc -l | tr -d ' ')
  fi
  if [[ "$count" -eq 0 ]]; then
    echo "No long dashes in tracked files"
    return 0
  fi
  if [[ "$SKIP_DASH" -eq 1 ]]; then
    echo "Skipped (--skip-dash): $count file(s) contain long dashes"
    return 0
  fi
  echo "$count file(s) contain long dashes:" >&2
  printf '%s\n' "$files" | head -n 20 >&2
  return 1
}

step_bundle_check() {
  local app="$WORK/dd/Build/Products/Debug/Alfos.app" f usage_count
  if [[ ! -d "$app" ]]; then
    echo "Missing app bundle: $app" >&2
    return 1
  fi
  for f in Assets.car AppIcon.icns PrivacyInfo.xcprivacy; do
    if [[ ! -f "$app/Contents/Resources/$f" ]]; then
      echo "Missing Contents/Resources/$f" >&2
      return 1
    fi
  done
  usage_count=$(plutil -p "$app/Contents/Info.plist" | grep -c UsageDescription || true)
  echo "Bundle resources present, UsageDescription keys: $usage_count"
  if [[ "$usage_count" -ne "$EXPECTED_USAGE_DESCRIPTIONS" ]]; then
    echo "Expected $EXPECTED_USAGE_DESCRIPTIONS UsageDescription keys" >&2
    return 1
  fi
}

run_step "clone" step_clone
run_step "swift build" step_release_build
run_step "tests" step_tests
run_step "xcodebuild" step_xcodebuild
run_step "personal data check" step_personal_data
run_step "tool count" step_tool_count
run_step "dash check" step_dash_check
run_step "bundle check" step_bundle_check

echo "VERIFY-OK"
echo "Work dir: $WORK"

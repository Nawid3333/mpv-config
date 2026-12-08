#!/usr/bin/env bash
# What mpv-auto-update.yml reports, run case by case against a stand-in for gh:
#  - report() (one report per failure): does it open an issue, comment on the open one, or
#    neither?
#  - the decision on mpv's own CI: a build whose commit failed there, or is still tested, is
#    skipped and reported nowhere; one that passed goes on to be tried.
# One line per case, then "<n> failed"; exits with that number.
#   bash tests/lib/report-step.sh .github/workflows/mpv-auto-update.yml
set -u
func=$(awk '
  /^          report\(\) \{/ { grab = 1 }
  grab { sub(/^          /, ""); print }
  grab && /^\}$/ { exit }' "$1")
if [ -z "$func" ]; then
  echo "report() was not found in $1"
  exit 1
fi
# from its heading to the next one
decision=$(awk '
  /^          # --- mpv.s own CI on the build.s commit: the decision/ { grab = 1; next }
  grab && /^          # --- / { exit }
  grab { sub(/^          /, ""); print }' "$1")
if [ -z "$decision" ]; then
  echo "the decision on mpv's own CI was not found in $1"
  exit 1
fi

LOG=$(mktemp)
BODY=$(mktemp)
# gh: what changes an issue is recorded; issue <n>'s texts are $TEXT_<n> ("fail": reading it
# fails). Anything else is unexpected, and recorded too.
gh() {
  case "$1 $2" in
    'issue view')
      local v="TEXT_$3"
      if [ "${!v-}" = fail ]; then return 1; fi
      printf '%s\n' "${!v-}"
      return 0 ;;
    'issue create') echo CREATE >> "$LOG"; echo 'https://github.com/o/r/issues/99'; return 0 ;;
    'issue edit') echo "EDIT $3" >> "$LOG"; return 0 ;;
    'issue comment') echo "COMMENT $3" >> "$LOG"; return 0 ;;
  esac
  echo "GH $1 $2" >> "$LOG"
  return 99
}
export -f gh

failed=0
verdict() { # case, what is expected, what happened
  if [ "$3" = "$2" ]; then
    echo "PASS $1"
  else
    echo "FAIL $1: '$3', expected '$2'"
    failed=$((failed + 1))
  fi
}
check() { # case, the changes expected, then the case's variables (issue=, TEXT_<n>=)
  local name=$1 want=$2
  shift 2
  : > "$LOG"
  : > "$BODY"
  # as GitHub runs a step: bash -e
  env issue= GH_REPO=o/r PREFIX='mpv update failed: ' OWNER=someone RUN_URL=https://example.invalid \
    LOG="$LOG" "$@" bash -e -c "$func"$'\n''report "$@"' _ \
    'failed 20261207' '20261207' "$BODY" > /dev/null 2>&1
  verdict "$name" "$want" "$(tr '\n' ' ' < "$LOG" | sed 's/ $//')"
}
KEY='<!-- mpv-auto-update: failed 20261207 -->'
OLDER='<!-- mpv-auto-update: failed 20261204 -->'
check 'no open issue: a new one' 'CREATE'
check 'the open issue has it already: nothing' '' issue=81 TEXT_81="a body
$KEY"
check "the open issue is another build's: retitled, a comment on it" 'EDIT 81 COMMENT 81' issue=81 TEXT_81="$OLDER"

# The decision, with report() and gh recording any call: "<calls> | <how it ended>".
decide() { # case, what is expected, mpv's own CI's verdict, its failed jobs
  : > "$LOG"
  env issue= latest=20261208 pinned=20261105 upstream_sha=afd386480c OWNER=someone GH_REPO=o/r \
    RUNNER_TEMP="$(dirname "$BODY")" upstream_ci="$3" upstream_failed="$4" LOG="$LOG" \
    bash -e -c 'report() { echo "REPORT $1" >> "$LOG"; }'$'\n'"$decision"$'\n''echo TRIED >> "$LOG"' > /dev/null 2>&1
  local how="exit $?"
  verdict "$1" "$2" "$(tr '\n' ' ' < "$LOG" | sed 's/ $//') | $how"
}
decide "mpv's CI failed on the commit: skipped, no report" ' | exit 0' failed 'win32 (x86_64-pc-windows-msvc, x64, windows-2025)'
decide "mpv's CI still runs on the commit: skipped, no report" ' | exit 0' pending ''
decide "mpv's CI cannot be read: skipped, no report" ' | exit 0' unknown ''
decide "mpv's CI passed on the commit: the build is tried" 'TRIED | exit 0' passed ''
decide 'no checks on the commit (a docs change): the build is tried' 'TRIED | exit 0' none ''
rm -f "$LOG" "$BODY"
echo "$failed failed"
exit "$failed"

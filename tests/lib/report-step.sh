#!/usr/bin/env bash
# report() of mpv-auto-update.yml (one report per failure), run case by case against a
# stand-in for gh: does it open an issue, comment on the open one, or neither?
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

LOG=$(mktemp)
BODY=$(mktemp)
# gh: what changes an issue is recorded; issue <n>'s texts are $TEXT_<n> ("fail": reading it
# fails); the closed reports last updated, as the --jq filter leaves them, are $CLOSED ("fail":
# the lookup fails). Only the closed issues by update time, newest first, are answered: in
# created order a report kept open for months and closed today falls behind newer ones.
gh() {
  if [ "$1" = api ]; then
    case "$2" in
      repos/o/r/issues\?*state=closed*) ;;
      *) echo "unexpected: gh $*" >&2; return 99 ;;
    esac
    if [[ "$2" != *sort=updated* || "$2" != *direction=desc* ]]; then echo "unexpected order: gh $*" >&2; return 99; fi
    if [ "$CLOSED" = fail ]; then return 1; fi
    printf '%s\n' $CLOSED
    return 0
  fi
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
  echo "unexpected: gh $*" >&2
  return 99
}
export -f gh

failed=0
check() { # case, the changes expected, then the case's variables (issue=, CLOSED=, TEXT_<n>=)
  local name=$1 want=$2
  shift 2
  : > "$LOG"
  : > "$BODY"
  # as GitHub runs a step: bash -e
  env issue= CLOSED= GH_REPO=o/r PREFIX='mpv update failed: ' OWNER=someone RUN_URL=https://example.invalid \
    LOG="$LOG" "$@" bash -e -c "$func"$'\n''report "$@"' _ \
    'upstream-failed 20261207' "20261207: mpv's own CI failed on its commit" "$BODY" > /dev/null 2>&1
  local got
  got=$(tr '\n' ' ' < "$LOG" | sed 's/ $//')
  if [ "$got" = "$want" ]; then
    echo "PASS $name"
  else
    echo "FAIL $name: '$got', expected '$want'"
    failed=$((failed + 1))
  fi
}
KEY='<!-- mpv-auto-update: upstream-failed 20261207 -->'
OLDER='<!-- mpv-auto-update: upstream-failed 20261204 -->'
check 'no report yet: a new issue' 'CREATE'
check 'the owner closed this report: not opened again' '' CLOSED='81 78' TEXT_81="$OLDER" TEXT_78="a body
$KEY"
check "closed reports of other builds only: a new issue" 'CREATE' CLOSED='78' TEXT_78="$OLDER"
check 'the open issue has it already: nothing' '' issue=81 TEXT_81="$KEY"
check "the open issue is another build's: retitled, a comment on it" 'EDIT 81 COMMENT 81' issue=81 TEXT_81="$OLDER"
check "the open issue is another build's, this report closed: nothing" '' issue=81 TEXT_81="$OLDER" CLOSED='78' TEXT_78="$KEY"
check 'the closed reports cannot be listed: a new issue' 'CREATE' CLOSED=fail
check 'a closed report cannot be read: a new issue' 'CREATE' CLOSED='78' TEXT_78=fail
rm -f "$LOG" "$BODY"
echo "$failed failed"
exit "$failed"

#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Resolve the root directory hosting this script to an absolute path, symbolic
# links resolved.
TAP_ROOTDIR=$(dirname -- "$(readlink -f "$0")")

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
: "${TAP_VERBOSE:=0}"

# Where to send logs
: "${TAP_LOG:=2}"

# Title of the results, in the summary and the annotations, e.g. the job name
: "${TAP_TITLE:="Tests"}"

# Directory that the test files named in the TAP output are relative to
: "${TAP_TESTS:="tests"}"

# Markdown file to append the summary of the results to, empty for none
: "${TAP_SUMMARY="${GITHUB_STEP_SUMMARY:-}"}"

# Print an error annotation for every failed test, defaults to on in GitHub
# workflows only
: "${TAP_ANNOTATE:="${GITHUB_ACTIONS:-false}"}"

# Maximum number of output lines of a failed test in its annotation
: "${TAP_LINES:=20}"

# shellcheck disable=SC1090 # modules are checked on their own
for module in common; do
  . "$TAP_ROOTDIR/../../../lib/$module.sh"
done

# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_DESCR="Copy the TAP output of tests/run.sh from stdin to stdout, summarise it and annotate failures for GitHub"

while getopts ":a:d:n:s:t:vh" opt; do
  case "$opt" in
    a) # Annotate failed tests: true or false
      TAP_ANNOTATE="$OPTARG";;
    d) # Directory that the test files in the TAP output are relative to
      TAP_TESTS="$OPTARG";;
    n) # Maximum number of output lines of a failed test in its annotation
      TAP_LINES="$OPTARG";;
    s) # Markdown file to append the summary to, empty for none
      TAP_SUMMARY="$OPTARG";;
    t) # Title of the results, e.g. the job name
      TAP_TITLE="$OPTARG";;
    v) # Increase verbosity, will otherwise log on errors/warnings only
      TAP_VERBOSE=$((TAP_VERBOSE+1));;
    h) # Print help and exit
      usage 0 "TAP";;
    ?)
      usage 1;;
  esac
done
shift $((OPTIND-1))

# Pass logging configuration and level to imported scripts
# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_LOG=$TAP_LOG KRUNVM_RUNNER_VERBOSE=$TAP_VERBOSE

[ "$TAP_LINES" -gt 0 ] 2>/dev/null || error "Number of lines must be a positive integer: $TAP_LINES"

# Output of the failed test being read, and details of all failures for the
# summary.
OUTPUT=$(mktemp)
DETAILS=$(mktemp)
trap 'rm -f "$OUTPUT" "$DETAILS"' EXIT

# Escape the data of a workflow command, read from stdin: % and line endings.
# Lines are joined with an encoded newline.
escape_data() {
  _ed_cr=$(printf '\r')
  _ed_out=
  while IFS= read -r _ed_line || [ -n "$_ed_line" ]; do
    _ed_line=$(printf '%s' "${_ed_line%"$_ed_cr"}" | sed -e 's/%/%25/g')
    _ed_out=${_ed_out:+"${_ed_out}%0A"}$_ed_line
  done
  printf '%s' "$_ed_out"
  unset _ed_cr _ed_out _ed_line
}

# Escape a property of a workflow command, passed as $1 on a single line.
escape_property() {
  printf '%s' "$1" | sed -e 's/%/%25/g' -e 's/:/%3A/g' -e 's/,/%2C/g'
}

# Print an error annotation, at file $2 and line $3 when not empty, titled $1,
# with the content of the file $4 as its message.
annotate() {
  _an_props="title=$(escape_property "$1")"
  if [ -n "$2" ]; then
    _an_props="file=$(escape_property "$2"),$_an_props"
    [ -n "$3" ] && _an_props="$_an_props,line=$3"
  fi
  _an_msg=$(sed -n "1,${TAP_LINES}p" "$4" | escape_data)
  printf '::error %s::%s\n' "$_an_props" "${_an_msg:-Test failed}"
  unset _an_props _an_msg
}

# Report the failed test named in $FAILED, if any, whose output is in $OUTPUT:
# annotate it and add its output to the details of the summary.
report() {
  [ -n "$FAILED" ] || return 0
  _rp_name=${FAILED%%:*}
  _rp_test=${FAILED#*:}
  # Test names are relative to the tests directory, or absolute.
  case "$_rp_name" in
    /*) _rp_file=$_rp_name;;
    *) _rp_file=${TAP_TESTS%/}/$_rp_name;;
  esac
  _rp_line=
  if [ -f "$_rp_file" ]; then
    _rp_line=$(grep -n -E "^${_rp_test}[[:space:]]*\(\)" "$_rp_file" | cut -d: -f1 | sed -n 1p) || true
  else
    _rp_file=
  fi
  if is_true "$TAP_ANNOTATE"; then
    annotate "$TAP_TITLE: $_rp_test" "$_rp_file" "$_rp_line" "$OUTPUT"
  fi
  {
    printf '<details><summary><code>%s</code></summary>\n\n' "$FAILED"
    printf '```text\n'
    cat "$OUTPUT"
    printf '```\n\n</details>\n\n'
  } >> "$DETAILS"
  : > "$OUTPUT"
  FAILED=
  unset _rp_name _rp_test _rp_file _rp_line
}

total=0
failed=0
skipped=0
plan=
FAILED=
while IFS= read -r line || [ -n "$line" ]; do
  printf '%s\n' "$line"
  case "$line" in
    "not ok "*)
      report
      total=$((total+1))
      failed=$((failed+1))
      FAILED=${line#not ok }
      FAILED=${FAILED#* - }
      ;;
    "ok "*"# SKIP"*)
      report
      total=$((total+1))
      skipped=$((skipped+1))
      ;;
    "ok "*)
      report
      total=$((total+1))
      ;;
    "#   "*)
      # tests/run.sh indents the output of a failed test after its result.
      [ -n "$FAILED" ] && printf '%s\n' "${line#"#   "}" >> "$OUTPUT"
      ;;
    1..*)
      report
      plan=${line#1..}
      ;;
  esac
done
report

passed=$((total-failed-skipped))
status=0
if [ -z "$plan" ] || [ "$plan" != "$total" ]; then
  headline="❌ $TAP_TITLE: did not finish, $total test(s) ran, $failed failed"
  if is_true "$TAP_ANNOTATE"; then
    printf '::error title=%s::%s\n' "$(escape_property "$TAP_TITLE")" "Tests did not finish: no or wrong plan in the TAP output"
  fi
  status=1
elif [ "$failed" -gt 0 ]; then
  headline="❌ $TAP_TITLE: $failed of $((total-skipped)) test(s) failed"
  status=1
else
  headline="✅ $TAP_TITLE: $passed test(s) passed"
fi
if [ "$skipped" -gt 0 ]; then
  headline="$headline, $skipped skipped"
fi

if [ -n "$TAP_SUMMARY" ]; then
  {
    printf '### %s\n\n' "$headline"
    cat "$DETAILS"
  } >> "$TAP_SUMMARY"
fi
verbose "$headline"
exit "$status"

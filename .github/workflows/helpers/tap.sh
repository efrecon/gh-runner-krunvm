#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Directory of this script, symbolic links resolved
TAP_ROOTDIR=$(dirname -- "$(readlink -f "$0")")

# Level of verbosity, logs go to stderr
: "${TAP_VERBOSE:=0}"

# Where to send logs
: "${TAP_LOG:=2}"

# Title of the results, in the summary and the annotations, e.g. the job name
: "${TAP_TITLE:="Tests"}"

# Directory that the test files named in the TAP output are relative to
: "${TAP_TESTS:="tests"}"

# Markdown file to append the summary of the results to, empty for none
: "${TAP_SUMMARY="${GITHUB_STEP_SUMMARY:-}"}"

# Annotate failed tests, on by default in GitHub workflows only
: "${TAP_ANNOTATE:="${GITHUB_ACTIONS:-false}"}"

# Maximum number of annotations, GitHub shows 10 errors per step
: "${TAP_ANNOTATIONS:=10}"

# Number of last output lines of a failed test in its annotation
: "${TAP_LINES:=20}"

# Number of last output lines of a failed test in the summary
: "${TAP_DETAILS:=200}"

# Maximum size of the summary file in bytes, GitHub refuses more than 1 MiB
: "${TAP_BYTES:=1000000}"

# Workspace that annotated files are relative to
: "${TAP_WORKSPACE:="${GITHUB_WORKSPACE:-$PWD}"}"

# shellcheck disable=SC1090 # modules are checked on their own
for module in common; do
  . "$TAP_ROOTDIR/../../../lib/$module.sh"
done

# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_DESCR="Copy the TAP output of tests/run.sh from stdin to stdout, summarise it and annotate failures for GitHub"

while getopts ":a:b:d:l:m:n:s:t:vh" opt; do
  case "$opt" in
    a) # Annotate failed tests: true or false
      TAP_ANNOTATE="$OPTARG";;
    b) # Maximum size of the summary file in bytes
      TAP_BYTES="$OPTARG";;
    d) # Directory that the test files in the TAP output are relative to
      TAP_TESTS="$OPTARG";;
    l) # Where to send logs
      TAP_LOG="$OPTARG";;
    m) # Maximum number of annotations
      TAP_ANNOTATIONS="$OPTARG";;
    n) # Number of last output lines of a failed test in its annotation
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


# Escape the data of a workflow command, read from stdin: % and line endings.
# Lines are joined with an encoded newline, DOS line endings are dropped.
escape_data() {
  _ed_cr=$(printf '\r')
  _ed_out=
  while IFS= read -r _ed_line || [ -n "$_ed_line" ]; do
    _ed_line=$(printf '%s' "${_ed_line%"$_ed_cr"}" | sed -e 's/%/%25/g' -e "s/$_ed_cr/%0D/g")
    _ed_out=${_ed_out:+"${_ed_out}%0A"}$_ed_line
  done
  printf '%s' "$_ed_out"
  unset _ed_cr _ed_out _ed_line
}

# Escape a property of a workflow command, passed as $1 on a single line.
escape_property() {
  printf '%s' "$1" | sed -e 's/%/%25/g' -e 's/:/%3A/g' -e 's/,/%2C/g'
}

# Escape HTML read from stdin, so test output cannot change the summary.
escape_html() {
  sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

# Print the last $2 lines of the file $1, after a note when lines are left out.
last_lines() {
  _ll_count=$(wc -l < "$1" | tr -d ' ')
  if [ "$_ll_count" -gt "$2" ]; then
    printf '... %d line(s) left out\n' "$((_ll_count - $2))"
  fi
  tail -n "$2" "$1"
  unset _ll_count
}

# Add an error annotation titled $1, at file $2 and line $3 when not empty,
# with the message $4, to the file ANNOTATIONS.
annotate() {
  is_true "$TAP_ANNOTATE" || return 0
  _an_props="title=$(escape_property "$1")"
  if [ -n "$2" ]; then
    _an_props="file=$(escape_property "$2"),$_an_props"
    [ -n "$3" ] && _an_props="$_an_props,line=$3"
  fi
  printf '::error %s::%s\n' "$_an_props" "$(printf '%s\n' "$4" | escape_data)" >> "$ANNOTATIONS"
  unset _an_props
}

# Print the annotations, at most TAP_ANNOTATIONS: the last one counts the
# failures left out when there are more.
annotations() {
  _as_count=$(wc -l < "$ANNOTATIONS" | tr -d ' ')
  if [ "$_as_count" -le "$TAP_ANNOTATIONS" ]; then
    cat "$ANNOTATIONS"
  else
    head -n "$((TAP_ANNOTATIONS - 1))" "$ANNOTATIONS"
    printf '::error title=%s::%s\n' "$(escape_property "$TAP_TITLE")" \
      "$((_as_count - TAP_ANNOTATIONS + 1)) more failed test(s), see the summary of the job"
  fi
  unset _as_count
}

# Print the path of the test file named $1 for annotations, relative to the
# workspace, or nothing when it is missing or outside the workspace.
test_file() {
  if glob_match "$1" '/*'; then
    _tf_file=$1
  else
    _tf_file=${TAP_TESTS%/}/$1
  fi
  if [ -f "$_tf_file" ]; then
    _tf_file=$(cd -P -- "$(dirname -- "$_tf_file")" && pwd -P)/${_tf_file##*/}
    _tf_ws=$(cd -P -- "$TAP_WORKSPACE" && pwd -P)
    # Not glob_match: the workspace is a path, which may hold glob characters.
    _tf_rel=${_tf_file#"$_tf_ws"/}
    if [ "$_tf_rel" != "$_tf_file" ]; then
      printf '%s' "$_tf_rel"
    fi
  fi
  unset _tf_file _tf_ws _tf_rel
}

# Report the failed test named in FAILED, whose output is in OUTPUT: annotate it
# and add its output to the details of the summary.
report() {
  [ -n "$FAILED" ] || return 0
  _rp_name=${FAILED%%:*}
  _rp_test=${FAILED#*:}
  _rp_file=$(test_file "$_rp_name")
  _rp_line=
  # Tests are functions: other names cannot be found, and could break the regex.
  if [ -n "$_rp_file" ] && ! glob_match "$_rp_test" '' '[0-9]*' '*[!A-Za-z0-9_]*'; then
    _rp_line=$(grep_lenient -n -E "^${_rp_test}[[:space:]]*\(\)" "${TAP_WORKSPACE%/}/$_rp_file" | cut -d: -f1 | sed -n 1p)
  fi
  _rp_msg=$(last_lines "$OUTPUT" "$TAP_LINES")
  annotate "$TAP_TITLE: $_rp_test" "$_rp_file" "$_rp_line" "${_rp_msg:-Test failed}"
  {
    printf '<details><summary><code>%s</code></summary>\n\n<pre>\n' "$(printf '%s' "$FAILED" | escape_html)"
    last_lines "$OUTPUT" "$TAP_DETAILS" | escape_html
    printf '</pre>\n\n</details>\n\n'
  } > "$BLOCK"
  # Keep 1 KiB for the headline and the note about failures left out.
  _rp_size=$(( $(wc -c < "$DETAILS") + $(wc -c < "$BLOCK") + SUMMARY_SIZE + 1024 ))
  if [ "$_rp_size" -le "$TAP_BYTES" ]; then
    cat "$BLOCK" >> "$DETAILS"
  else
    LEFT_OUT=$((LEFT_OUT + 1))
  fi
  : > "$OUTPUT"
  FAILED=
  unset _rp_name _rp_test _rp_file _rp_line _rp_msg _rp_size
}


main() {
  for _m_num in "$TAP_LINES" "$TAP_DETAILS" "$TAP_ANNOTATIONS" "$TAP_BYTES"; do
    [ "$_m_num" -gt 0 ] 2>/dev/null || error 'Line and annotation counts must be positive integers: %s' "$_m_num"
  done

  # Output of the failed test being read, details and annotations of all
  # failures.
  OUTPUT=$(mktemp)
  DETAILS=$(mktemp)
  BLOCK=$(mktemp)
  ANNOTATIONS=$(mktemp)
  trap 'rm -f "$OUTPUT" "$DETAILS" "$BLOCK" "$ANNOTATIONS"' EXIT
  SUMMARY_SIZE=0
  if [ -n "$TAP_SUMMARY" ] && [ -f "$TAP_SUMMARY" ]; then
    SUMMARY_SIZE=$(wc -c < "$TAP_SUMMARY" | tr -d ' ')
  fi
  LEFT_OUT=0

  FAILED=
  _m_total=0
  _m_failed=0
  _m_skipped=0
  _m_plan=
  while IFS= read -r _m_line || [ -n "$_m_line" ]; do
    printf '%s\n' "$_m_line"
    case "$_m_line" in
      "not ok "*)
        report
        _m_total=$((_m_total + 1))
        _m_failed=$((_m_failed + 1))
        FAILED=${_m_line#not ok }
        FAILED=${FAILED#* - }
        ;;
      "ok "*"# SKIP"*)
        report
        _m_total=$((_m_total + 1))
        _m_skipped=$((_m_skipped + 1))
        ;;
      "ok "*)
        report
        _m_total=$((_m_total + 1))
        ;;
      "#   "*)
        # tests/run.sh indents the output of a failed test after its result.
        if [ -n "$FAILED" ]; then printf '%s\n' "${_m_line#"#   "}" >> "$OUTPUT"; fi
        ;;
      1..*)
        report
        _m_plan=${_m_line#1..}
        ;;
    esac
  done
  report

  _m_status=1
  if [ -z "$_m_plan" ] || [ "$_m_plan" != "$_m_total" ]; then
    _m_headline="❌ $TAP_TITLE: did not finish, $_m_total test(s) ran, $_m_failed failed"
    annotate "$TAP_TITLE" "" "" "Tests did not finish: no or wrong plan in the TAP output"
  elif [ "$_m_failed" -gt 0 ]; then
    _m_headline="❌ $TAP_TITLE: $_m_failed of $((_m_total - _m_skipped)) test(s) failed"
  elif [ "$_m_total" -eq "$_m_skipped" ]; then
    _m_headline="❌ $TAP_TITLE: no tests ran"
  else
    _m_headline="✅ $TAP_TITLE: $((_m_total - _m_skipped)) test(s) passed"
    _m_status=0
  fi
  if [ "$_m_skipped" -gt 0 ]; then
    _m_headline="$_m_headline, $_m_skipped skipped"
  fi

  annotations
  if [ -n "$TAP_SUMMARY" ]; then
    {
      printf '### %s\n\n' "$_m_headline"
      cat "$DETAILS"
      if [ "$LEFT_OUT" -gt 0 ]; then
        printf '%d failed test(s) left out to keep the summary small, see the log of the job.\n' "$LEFT_OUT"
      fi
    } >> "$TAP_SUMMARY"
  fi
  verbose '%s' "$_m_headline"
  unset _m_num _m_total _m_failed _m_skipped _m_plan _m_line _m_headline
  return "$_m_status"
}


main "$@"

#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Version of the project, replaced in release archives.
KRUMIRU_VERSION="dev"

# A newline, to split or build lists with one element per line. Command
# substitution removes trailing newlines: the x keeps it, then goes.
KRUMIRU_NL=$(printf '\nx'); KRUMIRU_NL=${KRUMIRU_NL%x}


# Find the executable passed as an argument in the PATH variable and print it.
find_exec() {
  while IFS= read -r dir; do
    if [ -n "${dir}" ] && [ -d "${dir}" ]; then
      if [ -x "${dir%/}/$1" ] && [ "${dir%/}/$1" != "$(readlink -f "$0")" ]; then
        printf %s\\n "${dir%/}/$1"
        break
      fi
    fi
  done <<EOF
$(printf %s\\n "$PATH"|tr ':' '\n')
EOF
}

# Lowercase the argument, or stdin when called without arguments. Test the
# number of arguments, not emptiness: to_lower "" must not block on stdin.
# shellcheck disable=SC2120 # Take none or one argument
to_lower() {
  if [ "$#" = 0 ]; then
    tr '[:upper:]' '[:lower:]'
  else
    printf %s\\n "$1" | to_lower
  fi
}

# Append the line $2 to the variable named $1, a valid name, and end it with a
# newline: the variable holds a list, one element per line, e.g. paths that
# can contain spaces. The variable needs not be set beforehand.
line_append() {
  # Only $1 is expanded before eval, $2 is expanded by eval: it is never code.
  eval "$1=\"\${$1-}\$2\$KRUMIRU_NL\""
}

# Succeed when the string $1 matches at least one of the glob patterns in $2...
glob_match() {
  _gm_str=$1
  shift
  for _gm_pat; do
    # shellcheck disable=SC2254 # unquoted on purpose, so the pattern is a glob
    case "$_gm_str" in
      $_gm_pat) unset _gm_str _gm_pat; return 0;;
    esac
  done
  unset _gm_str _gm_pat
  return 1
}

# grep that also succeeds when no line matches, but still fails on errors.
grep_lenient() { grep "$@" || [ "$?" -eq 1 ]; }

# Print the value of the first key named $2 in the TOML file $1, whatever its
# table, without its quotes or trailing comment. Print nothing when absent.
toml_value() {
  sed -n "s/^[[:space:]]*${2}[[:space:]]*=[[:space:]]*//p" "$1" |
    sed -n 1p |
    sed -e 's/^"\([^"]*\)".*/\1/' -e t \
        -e "s/^'\([^']*\)'.*/\1/" -e t \
        -e 's/[[:space:]]*#.*//' -e 's/[[:space:]]*$//'
}

is_true() {
  glob_match "$(to_lower "${1:-}")" '1' 'true' 'yes' 'y' 'on' 't'
}

# Print a random string of alphanumerical characters, of the length passed as
# an argument, 7 by default, without a trailing newline. Read random bytes by
# chunks, rather than tr reading /dev/urandom until killed by SIGPIPE: when
# SIGPIPE is ignored, e.g. in GitHub Actions, the BSD tr, e.g. on macOS, does
# not stop on write errors, and would read forever.
# shellcheck disable=SC2120 # Function has good default.
random_string() {
  _rs_len=${1:-7}
  # cut cannot select 0 characters.
  [ "$_rs_len" -gt 0 ] || return 0
  _rs_str=
  while [ "${#_rs_str}" -lt "$_rs_len" ]; do
    _rs_str=${_rs_str}$(head -c 256 /dev/urandom | LC_ALL=C tr -dc 'a-zA-Z0-9')
  done
  printf %s "$_rs_str" | cut -c "1-$_rs_len" | tr -d '\n'
}

usage() {
  # Called with a non-zero status from the ?) case of the scripts' silent
  # getopts loops, where $opt is : for a missing argument and $OPTARG the option.
  # Logging is not set up yet, hence printf.
  if [ "${1:-0}" != 0 ] && [ -n "${OPTARG:-}" ]; then
    case "${opt:-}:$OPTARG" in
      *:-) printf 'Long options are not supported\n\n' >&2;;
      ::*) printf 'Option -%s requires an argument\n\n' "$OPTARG" >&2;;
      *) printf 'Unknown option -%s\n\n' "$OPTARG" >&2;;
    esac
  fi
  # This uses the comments behind the options to show the help. Not extremly
  # correct, but effective and simple.
  echo "$0 $KRUMIRU_VERSION -- ${KRUMIRU_DESCR:-"Part of the krumiru project"}" && \
    grep "[[:space:]].) #" "$0" |
    sed 's/#//' |
    sed -E 's/([a-zA-Z-])\)/-\1/'
  if [ -n "${2:-}" ]; then
    printf '\nCurrent state:\n'
    # Hide secrets: tokens, the PAT and the secret of the termination files.
    set | grep -E "^${2}_" | grep -vE '^[A-Z0-9_]*_(TOKEN|PAT|SECRET)(_[A-Z0-9_]*)?=' |
      sed -E 's/^([A-Z])/  \1/g'
  fi
  exit "${1:-0}"
}

check_command() {
  OPTIND=1
  _hard=1
  _warn=0
  while getopts ":sw" _opt; do
    case "$_opt" in
      s) # Soft check, return an error code instead of exiting
        _hard=0;;
      w) # Print a warning when soft checking
        _warn=1;;
      ?)
        error "-%s is an unrecognised option, or misses its argument" "$OPTARG";;
    esac
  done
  shift $((OPTIND-1))
  if [ -z "$1" ]; then
    error "No command specified for checking"
  fi
  trace "Checking $1 is an accessible command"
  if ! command -v "$1" >/dev/null 2>&1; then
    if is_true "$_hard"; then
      error "Command not found: $1"
    elif is_true "$_warn"; then
      warn "Command not found: $1"
    fi
    return 1
  fi
}

# Remove the caches of the package managers, and the apt package lists, to save
# on image size. Call at the end of each image build step that installed
# packages. Lists need to be refreshed (apt-get update) before installing more
# packages.
clean_packages() {
  if command -v apt-get >/dev/null 2>&1; then
    debug "Cleaning apt caches and package lists"
    apt-get clean
    rm -rf /var/lib/apt/lists/*
  fi
  if command -v dnf >/dev/null 2>&1; then
    debug "Cleaning dnf caches"
    dnf clean all
    rm -rf /var/cache/dnf /var/cache/libdnf5
  fi
  # pip and other tools run as root during the build cache there.
  rm -rf /root/.cache
}

tac() {
  awk '{ buffer[NR] = $0; } END { for(i=NR; i>0; i--) { print buffer[i] } }'
}

# This is the same as pgrep -P, but using ps and awk. The option (and keywords)
# used also exist on macOS, so this implementation should be cross platform.
pgrep_P() {
  ps -A -o pid,ppid | awk -v pid="$1" '$2 == pid { print $1 }'
}

ps_tree() {
  if [ -n "$1" ]; then
    printf %s\\n "$1"
    for _pid in $(pgrep_P "$1"); do
      ps_tree "$_pid"
    done
  fi
}

# Print those of the pids passed as arguments that are still running. Prefer ps
# -p, which sees all processes whatever their owner. Fall back to kill -0 when ps
# does not support -p (busybox, e.g. Alpine): kill -0 also fails (EPERM) on
# running processes owned by other users.
running() {
  if ps -o pid= -p "$$" >/dev/null 2>&1; then
    # Construct a comma separated list of pids to check
    _pidlist=
    for _pid; do
      _pidlist="${_pidlist},${_pid}"
    done
    if [ -n "$_pidlist" ]; then
      # ps fails when none of the pids are running: not an error.
      { ps -o pid= -p "${_pidlist#,}" 2>/dev/null || true; } | awk '{ print $1 }'
    fi
  else
    for _pid; do
      if kill -0 "$_pid" 2>/dev/null; then
        printf %s\\n "$_pid"
      fi
    done
  fi
}

waitpid() {
  # Construct the list of those pids that are still running
  _running=$(running "$@")

  # If not empty, sleep and try again with the list of running pids (so we avoid
  # having the same PID that would reappear -- very unlikely)
  if [ -n "$_running" ]; then
    sleep 1
    # shellcheck disable=SC2086 # We want to expand the list of pids
    waitpid $_running
  fi
}

# Kill the background process which PID is passed as an argument, and all its
# descendants, children first. Killing the process only would leave them
# behind, e.g. its sleep. Only when it is still a child of the calling shell:
# once ended, its PID might have been reused by an unrelated process.
kill_background() {
  # PID of the calling shell, also in subshells, where $$ is the one of the
  # main shell: the parent of a process it starts.
  _self=$(exec sh -c 'printf %s\\n "$PPID"')
  _procs=$(ps -A -o pid,ppid 2>/dev/null) || return 0
  _owned=0
  while read -r _pid _ppid; do
    if [ "$_pid" = "$1" ] && [ "$_ppid" = "$_self" ]; then
      _owned=1
    fi
  done <<EOF
$_procs
EOF
  if [ "$_owned" = 0 ]; then
    debug "Process $1 is not a child, not killing it"
    return 0
  fi
  for _pid in $(ps_tree "$1" | tac); do
    kill "$_pid" 2>/dev/null || true
  done
}

kill_tree() {
  verbose "Killing process tree for $1"
  for pid in $(ps_tree "$1"|tac); do
    debug "Killing process $pid"
    kill -s "${2:-TERM}" -- "$pid" 2>/dev/null
  done
}


find_pattern() {
  _type=$(to_lower "${2:-f}")
  find "$(dirname "$1")/" \
    -maxdepth 1 \
    -name "$(basename "$1")" \
    -type "${_type#-}" 2>/dev/null
}


# Wait for a path to exist
# $1 is the test to perform, e.g. -f for file (default), -d for directory, etc.
# $2 is the path/pattern to wait for
# $3 is the timeout in seconds
# $4 is the interval in seconds
wait_path() {
  _interval="${4:-1}"
  _elapsed=0

  while [ -z "$(find_pattern "$2" "$1")" ]; do
    if [ "${3:-60}" -gt 0 ] && [ "$_elapsed" -ge "${3:-60}" ]; then
      error "Timeout waiting for $2"
    fi
    _elapsed=$((_elapsed+_interval))
    sleep "$_interval"
    debug "Waiting for $2"
  done
}

check_number() {
  if ! printf %d\\n "$1" >/dev/null 2>&1; then
    if [ -n "${2:-}" ]; then
      error "$2 is an invalid number: $1"
    else
      error "Invalid number: $1"
    fi
  fi
}

check_positive_number() {
  check_number "$1" "$2"
  if [ "$1" -le 0 ]; then
    if [ -n "${2:-}" ]; then
      error "$2 must be a positive number: $1"
    else
      error "Invalid positive number: $1"
    fi
  fi
}


# PML: Poor Man's Logging
_log() {
  # - as the destination drops all logs, e.g. to keep a function quiet.
  if [ "$KRUMIRU_LOG" = - ]; then return 0; fi
  # Capture level and shift it away, rest will be passed blindly to printf
  _lvl=${1:-LOG}; shift
  if [ -z "${KRUMIRU_BIN:-}" ]; then
    KRUMIRU_BIN=$(basename "$0")
    KRUMIRU_BIN=${KRUMIRU_BIN%.sh}
  fi
  # shellcheck disable=SC2059 # We want to expand the format string
  printf '[%s] [%s] [%s] %s\n' \
    "${KRUMIRU_BIN:-$(basename "$0")}" \
    "$_lvl" \
    "$(date +'%Y%m%d-%H%M%S')" \
    "$(printf "$@")" \
    >&"$KRUMIRU_LOG"
}
trace() { if [ "${KRUMIRU_VERBOSE:-0}" -ge "3" ]; then _log TRC "$@"; fi; }
debug() { if [ "${KRUMIRU_VERBOSE:-0}" -ge "2" ]; then _log DBG "$@"; fi; }
verbose() { if [ "${KRUMIRU_VERBOSE:-0}" -ge "1" ]; then _log NFO "$@"; fi; }
info() { if [ "${KRUMIRU_VERBOSE:-0}" -ge "1" ]; then _log NFO "$@"; fi; }
warn() { _log WRN "$@"; }
error() { _log ERR "$@" && exit 1; }

sublog() {
  if [ "$KRUMIRU_LOG" = - ]; then return 0; fi
  # Eagerly wait for the log file to exist
  while ! [ -f "${1-0}" ]; do sleep 0.1; done
  debug "$1 now present on disk"

  # Then reroute its content through our logging printf style
  tail -n +0 -f "$1" 2>/dev/null | while IFS= read -r line; do
    if [ -n "$line" ]; then
      printf '[%s] [%s] %s\n' \
        "${2:-}@${KRUMIRU_BIN:-$(basename "$0")}" \
        "$(date +'%Y%m%d-%H%M%S')" \
        "$line" \
        >&"$KRUMIRU_LOG"
    fi
  done
}

#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Version of the project, replaced in release archives.
KRUNVM_RUNNER_VERSION="dev"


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

is_true() {
  case "$(to_lower "${1:-}")" in
    1 | true | yes | y | on | t) return 0;;
    *) return 1;;
  esac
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
  echo "$0 $KRUNVM_RUNNER_VERSION -- ${KRUNVM_RUNNER_DESCR:-"Part of the gh-krunvm-runner project"}" && \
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

# Get the value of a variable in an env file. The function enforces sourcing in
# a separate process to avoid leaking out the sources variables.
get_env() (
  # Only accept valid variable names, since the name is passed to eval.
  case "${2:-}" in
    "" | [0-9]* | *[!A-Za-z0-9_]*) return 1;;
  esac
  if [ "$#" -ge 2 ]; then
    if [ -f "$1" ]; then
      # shellcheck disable=SC1090 # We want to source the file. Danger zone!
      . "$1"

      eval printf %s "\"\$$2\"" || true
    fi
  fi
)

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
  # Capture level and shift it away, rest will be passed blindly to printf
  _lvl=${1:-LOG}; shift
  if [ -z "${KRUNVM_RUNNER_BIN:-}" ]; then
    KRUNVM_RUNNER_BIN=$(basename "$0")
    KRUNVM_RUNNER_BIN=${KRUNVM_RUNNER_BIN%.sh}
  fi
  # shellcheck disable=SC2059 # We want to expand the format string
  printf '[%s] [%s] [%s] %s\n' \
    "${KRUNVM_RUNNER_BIN:-$(basename "$0")}" \
    "$_lvl" \
    "$(date +'%Y%m%d-%H%M%S')" \
    "$(printf "$@")" \
    >&"$KRUNVM_RUNNER_LOG"
}
trace() { if [ "${KRUNVM_RUNNER_VERBOSE:-0}" -ge "3" ]; then _log TRC "$@"; fi; }
debug() { if [ "${KRUNVM_RUNNER_VERBOSE:-0}" -ge "2" ]; then _log DBG "$@"; fi; }
verbose() { if [ "${KRUNVM_RUNNER_VERBOSE:-0}" -ge "1" ]; then _log NFO "$@"; fi; }
info() { if [ "${KRUNVM_RUNNER_VERBOSE:-0}" -ge "1" ]; then _log NFO "$@"; fi; }
warn() { _log WRN "$@"; }
error() { _log ERR "$@" && exit 1; }

# Read the env file at $1, made of KEY=VALUE lines. Blank lines, comments and an
# optional leading "export" are allowed. Values can be single- or double-quoted,
# unquoted values end at a whitespace-preceded #. Values are never evaluated.
# Lines with an unterminated quote are ignored, text after a closing quote too.
# $2 is a space-separated list of names to skip, e.g. those already in the
# environment. $3 is a space-separated list of names to set without exporting
# them, e.g. secrets. Only names starting with one of the prefixes in $4... are
# set, and exported so child processes inherit them.
# shellcheck disable=SC2094 # $1 is only mentioned in logs, never written to
env_load() {
  _el_file=$1
  _el_skip=" $2 "
  _el_private=" $3 "
  shift 3
  _el_cr=$(printf '\r')
  _el_lineno=0
  while IFS= read -r _el_line || [ -n "$_el_line" ]; do
    _el_lineno=$((_el_lineno + 1))
    # Remove DOS line endings and leading whitespace.
    _el_line=${_el_line%"$_el_cr"}
    _el_line=${_el_line#"${_el_line%%[![:space:]]*}"}
    case "$_el_line" in
      ""|"#"*) continue;;
      export[[:space:]]*)
        _el_line=${_el_line#export}
        _el_line=${_el_line#"${_el_line%%[![:space:]]*}"}
        ;;
    esac
    case "$_el_line" in
      *=*) ;;
      *) warn "%s:%d: Not a KEY=VALUE line, ignored" "$_el_file" "$_el_lineno"; continue;;
    esac

    _el_name=${_el_line%%=*}
    _el_name=${_el_name%"${_el_name##*[![:space:]]}"}
    case "$_el_name" in
      "" | [0-9]* | *[!A-Za-z0-9_]*)
        warn "%s:%d: Invalid variable name %s, ignored" "$_el_file" "$_el_lineno" "$_el_name"; continue;;
    esac
    _el_known=0
    for _el_pfx; do
      case "$_el_name" in
        "$_el_pfx"*) _el_known=1; break;;
      esac
    done
    if [ "$_el_known" = 0 ]; then
      warn "%s:%d: %s does not start with any of: %s, ignored" "$_el_file" "$_el_lineno" "$_el_name" "$*"
      continue
    fi
    case "$_el_skip" in
      *" $_el_name "*)
        trace "%s:%d: %s cannot be set from this file, ignored" "$_el_file" "$_el_lineno" "$_el_name"
        continue;;
    esac

    _el_value=${_el_line#*=}
    _el_value=${_el_value#"${_el_value%%[![:space:]]*}"}
    case "$_el_value" in
      \"*|\'*)
        _el_quote=${_el_value%"${_el_value#?}"}
        _el_value=${_el_value#?}
        case "$_el_value" in
          *"$_el_quote"*) ;;
          *)
            warn "%s:%d: Unterminated quote in the value of %s, ignored" "$_el_file" "$_el_lineno" "$_el_name"
            continue;;
        esac
        _el_rest=${_el_value#*"$_el_quote"}
        _el_rest=${_el_rest#"${_el_rest%%[![:space:]]*}"}
        case "$_el_rest" in
          ""|"#"*) ;;
          *) warn "%s:%d: Text after the closing quote of %s, ignored" "$_el_file" "$_el_lineno" "$_el_name";;
        esac
        _el_value=${_el_value%%"$_el_quote"*}
        ;;
      *)
        # Strip comments before trimming, as "KEY= # comment" is an empty value.
        _el_value=${_el_line#*=}
        _el_value=${_el_value%%[[:space:]]#*}
        _el_value=${_el_value#"${_el_value%%[![:space:]]*}"}
        _el_value=${_el_value%"${_el_value##*[![:space:]]}"}
        ;;
    esac

    trace "%s:%d: Setting %s" "$_el_file" "$_el_lineno" "$_el_name"
    case "$_el_private" in
      *" $_el_name "*)
        # Never exported, not even for a moment: the commands run while
        # loading, e.g. to log, would inherit it.
        unset "$_el_name"
        # shellcheck disable=SC2229 # reads into the variable named by $_el_name
        IFS= read -r "$_el_name" <<EOF || true
$_el_value
EOF
        ;;
      *) export "$_el_name=$_el_value";;
    esac
  done < "$_el_file"
  unset _el_file _el_skip _el_private _el_cr _el_lineno _el_line _el_name _el_known _el_pfx _el_value _el_quote _el_rest
}

# Warn when other users could change the env file at $1: it is not owned by us
# or root, or is group- or world-writable. Also warn when it is group- or
# world-readable and sets one of the secret variables named in $2...
env_check() {
  _ec_file=$1
  shift
  # ls output is POSIX, stat options are not. -L checks what is actually read.
  read -r _ec_mode _ec_links _ec_uid _ec_rest <<EOF
$(ls -lnL -- "$_ec_file")
EOF
  _ec_me=$(id -u)
  if [ "$_ec_uid" != "$_ec_me" ] && [ "$_ec_uid" != 0 ]; then
    warn "%s is owned by uid %s, neither you (%s) nor root" "$_ec_file" "$_ec_uid" "$_ec_me"
  fi
  case "$_ec_mode" in
    ?????w*|????????w*) warn "%s can be changed by other users, chmod go-w" "$_ec_file";;
  esac
  case "$_ec_mode" in
    ????r*|???????r*)
      for _ec_name; do
        if grep -qE "^[[:space:]]*(export[[:space:]]+)?${_ec_name}[[:space:]]*=" "$_ec_file"; then
          warn "%s sets %s and can be read by other users, chmod 600" "$_ec_file" "$_ec_name"
        fi
      done
      ;;
  esac
  unset _ec_file _ec_mode _ec_links _ec_uid _ec_rest _ec_me _ec_name
}

# Print the space-separated names of set variables starting with one of the
# prefixes in $1...
env_names() {
  _en_re=$(printf '%s|' "$@")
  set | { grep -oE "^(${_en_re%|})[A-Za-z0-9_]*=" || true; } | tr -d = | tr '\n' ' '
  unset _en_re
}

# Check and load the env files named in the space-separated list $2 from each
# directory of the colon-separated list $1, in order. $3, $4 and $5... are the
# skip list, the private names and the prefixes, as for env_load.
env_search() {
  _es_path=$1; _es_names=$2; _es_skip=$3; _es_private=$4
  shift 4
  # Split on colons and spaces only: directory and file names are never globbed.
  case $- in *f*) _es_glob=-f;; *) _es_glob=+f;; esac
  set -f
  _es_ifs=$IFS; IFS=:
  for _es_dir in $_es_path; do
    IFS=$_es_ifs
    [ -n "$_es_dir" ] && [ -d "$_es_dir" ] || continue
    for _es_name in $_es_names; do
      _es_file=${_es_dir%/}/$_es_name
      [ -f "$_es_file" ] || continue
      verbose "Reading env file: $_es_file"
      # shellcheck disable=SC2086 # private names are a space-separated list
      env_check "$_es_file" $_es_private
      env_load "$_es_file" "$_es_skip" "$_es_private" "$@"
    done
  done
  IFS=$_es_ifs
  set "$_es_glob"
  unset _es_path _es_names _es_skip _es_private _es_glob _es_ifs _es_dir _es_name _es_file
}

# Keep the variables named $1... set, but stop exporting them, so the commands
# run from here do not inherit them. Only single-line values are kept whole.
unexport() {
  for _ue_name; do
    # printenv only sees exported variables, i.e. the ones to change.
    _ue_value=$(printenv "$_ue_name") || continue
    unset "$_ue_name"
    # shellcheck disable=SC2229 # reads into the variable named by $_ue_name
    IFS= read -r "$_ue_name" <<EOF || true
$_ue_value
EOF
  done
  unset _ue_name _ue_value
}

# Replace the shell with the command after --, exporting the variables named
# before it. Call it in the background or a subshell, so the caller keeps them
# unexported and, in the background, $! is the PID of the command.
exec_exported() {
  while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do
    # shellcheck disable=SC2163 # exports the variable named by $1
    export "$1"
    shift
  done
  shift
  exec "$@"
}

sublog() {
  # Eagerly wait for the log file to exist
  while ! [ -f "${1-0}" ]; do sleep 0.1; done
  debug "$1 now present on disk"

  # Then reroute its content through our logging printf style
  tail -n +0 -f "$1" 2>/dev/null | while IFS= read -r line; do
    if [ -n "$line" ]; then
      printf '[%s] [%s] %s\n' \
        "${2:-}@${KRUNVM_RUNNER_BIN:-$(basename "$0")}" \
        "$(date +'%Y%m%d-%H%M%S')" \
        "$line" \
        >&"$KRUNVM_RUNNER_LOG"
    fi
  done
}

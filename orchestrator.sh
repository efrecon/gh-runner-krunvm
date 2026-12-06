#!/bin/sh

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# This is a readlink -f implementation so this script can (perhaps) run on MacOS
abspath() {
  is_abspath() {
    case "$1" in
      /* | ~*) true;;
      *) false;;
    esac
  }

  if [ -d "$1" ]; then
    ( cd -P -- "$1" && pwd -P )
  elif [ -L "$1" ]; then
    if is_abspath "$(readlink "$1")"; then
      abspath "$(readlink "$1")"
    else
      abspath "$(dirname "$1")/$(readlink "$1")"
    fi
  else
    printf %s\\n "$(abspath "$(dirname "$1")")/$(basename "$1")"
  fi
}

# Resolve the root directory hosting this script to an absolute path, symbolic
# links resolved.
ORCHESTRATOR_ROOTDIR=$( cd -P -- "$(dirname -- "$(command -v -- "$(abspath "$0")")")" && pwd -P )

# shellcheck disable=SC1090 # modules are checked on their own
for module in common env microvm; do
  . "$ORCHESTRATOR_ROOTDIR/lib/$module.sh"
done

# Prevent already exported secrets to leak further down the process tree. Will
# only reach the runner process.
unexport RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET

# Colon-separated directories where to look for env files. Environment only.
: "${ORCHESTRATOR_PATH:="/etc:/usr/local/etc:${XDG_CONFIG_HOME:-"${HOME:+"$HOME/.config"}"}:${HOME:-}"}"

# Space-separated names of the env files to look for in each directory, later
# files override earlier ones. Environment only.
: "${ORCHESTRATOR_ENVFILES:="krumiru.env .krumiru.env"}"

# Read the env files before the defaults below, so these keep the values from
# the files. Options are not parsed yet: log as per the environment.
KRUMIRU_LOG=${ORCHESTRATOR_LOG:-2}
KRUMIRU_VERBOSE=${ORCHESTRATOR_VERBOSE:-0}

# Set NAME from the file at NAME_FILE, e.g. a Docker secret, for the variables
# of the environment. They then take precedence over the env files, as NAME.
env_from_files "RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET" ORCHESTRATOR_ RUNNER_

# Variables already set take precedence over the files: they come from the
# environment, secrets included once unexported, or are internal and never
# read, e.g. ORCHESTRATOR_ROOTDIR, which locates the runner.sh to run. Remember
# the names of those from the environment: they also take precedence over the
# files of the pools.
envnames=$(env_names ORCHESTRATOR_ RUNNER_)
env_search "$ORCHESTRATOR_PATH" "$ORCHESTRATOR_ENVFILES" \
  "ORCHESTRATOR_PATH ORCHESTRATOR_ENVFILES ORCHESTRATOR_ROOTDIR ORCHESTRATOR_ENVIRONMENT ORCHESTRATOR_PIDS $envnames" \
  "RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET" \
  ORCHESTRATOR_ RUNNER_

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
: "${ORCHESTRATOR_VERBOSE:=0}"

# Where to send logs
: "${ORCHESTRATOR_LOG:=2}"

# Number of runners to create
: "${ORCHESTRATOR_RUNNERS:=1}"

# Prefix to use for the VM name. The VM name will be $ORCHESTRATOR_PREFIX-xxx.
# All VMs prefixed with this name will be deleted on exit.
: "${ORCHESTRATOR_PREFIX:="krumiru"}"

# Should the runner be isolated in its own environment. This will pass all
# configuration down to the runner starter script as an environment variable to
# avoid leaking secrets in the command line. The file will be removed as soon as
# used.
: "${ORCHESTRATOR_ISOLATION:="1"}"

# Number of seconds to sleep between microVM creation at start, unless isolation
# has been turned on.
: "${ORCHESTRATOR_SLEEP:="30"}"

# Runtime to use when managing microVMs.
: "${ORCHESTRATOR_RUNTIME:=""}"

# Space-separated pools of runners to create, e.g. "small large". Each pool is
# configured by the krumiru.d/<pool>.env files of the directories in
# ORCHESTRATOR_PATH, or by the file at the path given instead of a name, i.e.
# containing a /. Empty for a single pool, without a name.
: "${ORCHESTRATOR_POOLS:=""}"

# shellcheck disable=SC2034 # Used in sourced scripts
KRUMIRU_DESCR="Run libkrun-based GitHub runners on a single host, arguments after -- go to runner.sh"

# Names that the files of the pools cannot set: those of the environment, of
# the options given, and the RUNNER_ variables that this script sets.
poolskip="$envnames RUNNER_PREFIX RUNNER_VERBOSE RUNNER_LOG RUNNER_RUNTIME RUNNER_ENVIRONMENT RUNNER_POOL"

# Pools given with -P, one per line: paths to env files can hold spaces.
_pools=

while getopts ":s:Il:n:p:P:R:Vvh" opt; do
  case "$opt" in
    s) # Number of seconds to sleep between microVM creation at start, when no isolation
      ORCHESTRATOR_SLEEP="$OPTARG";;
    I) # Turn off variables isolation (not recommended, security risk)
      ORCHESTRATOR_ISOLATION=0;;
    l) # Where to send logs
      ORCHESTRATOR_LOG="$OPTARG";;
    n) # Number of runners to create, in each pool
      ORCHESTRATOR_RUNNERS="$OPTARG"
      poolskip="$poolskip ORCHESTRATOR_RUNNERS";;
    p) # Prefix to use for the VM name
      ORCHESTRATOR_PREFIX="$OPTARG";;
    P) # Pool of runners to create, a name or the path to its env file. Repeat for more pools
      # The list holds one pool per line: an empty pool or a newline would
      # silently drop pools or add some.
      if glob_match "$OPTARG" '' "*$KRUMIRU_NL*"; then
        error "Invalid pool '%s' given with -P, it must not be empty nor span lines" "$OPTARG"
      fi
      line_append _pools "$OPTARG";;
    R) # Runtime to use when managing microVMs, msb, podman+krun or krunvm. Empty==first available
      ORCHESTRATOR_RUNTIME="$OPTARG"
      poolskip="$poolskip ORCHESTRATOR_RUNTIME";;
    V) # Print version and exit
      printf %s\\n "$KRUMIRU_VERSION"; exit 0;;
    v) # Increase verbosity, will otherwise log on errors/warnings only
      ORCHESTRATOR_VERBOSE=$((ORCHESTRATOR_VERBOSE+1));;
    h) # Print help and exit
      usage 0 "(ORCHESTRATOR|RUNNER)";;
    ?)
      usage 1;;
  esac
done
shift $((OPTIND-1))

# Pass logging configuration and level to imported scripts
# shellcheck disable=SC2034 # Used in sourced scripts
KRUMIRU_LOG=$ORCHESTRATOR_LOG KRUMIRU_VERBOSE=$ORCHESTRATOR_VERBOSE


# Remove the microVMs of all loops, for each runtime in use, see the runtimes
# variable. Each runtime in a subshell: the functions of
# lib/microvm.sh work with one runtime at a time.
cleanup_microvms() {
  for _cm_runtime in ${runtimes:-}; do
    (
      microvm_runtime "$_cm_runtime"
      # set -e is off on the left of ||: record failures, try all microVMs.
      _cm_failed=0
      while IFS= read -r vm; do
        if [ -n "$vm" ]; then
          verbose "Removing microVM $vm"
          microvm_delete "$vm" || _cm_failed=1
        fi
      done <<EOF
$(microvm_list | grep -E "^${ORCHESTRATOR_PREFIX}-")
EOF
      microvm_cleanup || _cm_failed=1
      [ "$_cm_failed" = 0 ]
    ) || warn "Could not remove all microVMs of the %s runtime" "$_cm_runtime"
  done
}

cleanup() {
  trap '' EXIT

  for pid in ${ORCHESTRATOR_PIDS:-}; do
    verbose "Killing runner loop $pid"
    kill "$pid" 2>/dev/null || true
  done
  verbose "Waiting for runners to die"
  # shellcheck disable=SC2086 # We want to wait for all pids
  waitpid ${ORCHESTRATOR_PIDS:-}

  cleanup_microvms

  if [ -n "${ORCHESTRATOR_ENVIRONMENT:-}" ]; then
    verbose "Removing isolation environment $ORCHESTRATOR_ENVIRONMENT"
    rm -rf "$ORCHESTRATOR_ENVIRONMENT"
  fi
}

# Print the name of the pool $1, a name or the path to its env file, i.e. the
# basename of the file without its .env extension.
pool_name() {
  _pn_name=${1##*/}
  printf %s\\n "${_pn_name%.env}"
  unset _pn_name
}

# Print the env files of the pool $1, one per line, in the order to read them:
# the file at $1 when it is a path, i.e. contains a /, otherwise the
# krumiru.d/$1.env files found in the directories of ORCHESTRATOR_PATH.
pool_files() {
  if glob_match "$1" '*/*'; then
    if [ -f "$1" ]; then
      printf %s\\n "$1"
    fi
  else
    env_find "$ORCHESTRATOR_PATH" "krumiru.d/$1.env"
  fi
}

# Load the env files of the pool $1 into the current shell, later files
# overriding earlier ones. They override the env files of the orchestrator, but
# not the environment or the options, see the poolskip variable. They can only
# set the number of runners, the runtime and RUNNER_ variables.
pool_load() {
  _pl_files=$(pool_files "$1")
  while IFS= read -r _pl_file; do
    [ -n "$_pl_file" ] || continue
    env_load "$_pl_file" "$poolskip" "RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET" \
      ORCHESTRATOR_RUNNERS ORCHESTRATOR_RUNTIME RUNNER_
  done <<EOF
$_pl_files
EOF
  unset _pl_files _pl_file
}

# Print the number of runners and the runtime of the pool $1 to file descriptor
# 3, once its env files loaded. Run in a subshell: loading the files changes
# the current shell. This also reports problems with the files, once.
pool_spec() {
  if [ "$1" != "-" ]; then
    pool_load "$1"
  fi
  check_positive_number "$ORCHESTRATOR_RUNNERS" "Number of runners${2:+" in pool $2"}"
  # Probe with storage of its own: the cleanup below removes it, never one
  # inherited from the environment, which the loops use.
  # shellcheck disable=SC2034 # read by microvm_runtime, in lib/microvm.sh
  KRUMIRU_STORAGE=
  microvm_runtime "$ORCHESTRATOR_RUNTIME"
  microvm_cleanup
  printf '%s %s\n' "$ORCHESTRATOR_RUNNERS" "$KRUMIRU_RUNTIME" >&3
}

# Decide which runner loops to create, pool after pool, into the
# _ORCHESTRATOR_PLAN variable, one line per pool: number of runners, runtime,
# then the pool as given, a name or the path to its env file, or - for the
# single pool without a name. $1 holds the pools given with -P, one per line.
pools_plan() {
  _ORCHESTRATOR_PLAN=
  _pp_pools=$1
  _pp_seen=" "

  # Pools are never globbed against files.
  if glob_match "$-" '*f*'; then _pp_glob=-f; else _pp_glob=+f; fi
  set -f
  if [ -z "$_pp_pools" ]; then
    for _pp_pool in $ORCHESTRATOR_POOLS; do
      line_append _pp_pools "$_pp_pool"
    done
  fi

  _pp_ifs=$IFS; IFS=$KRUMIRU_NL
  for _pp_pool in ${_pp_pools:-"-"}; do
    IFS=$_pp_ifs
    if [ "$_pp_pool" = "-" ]; then
      _pp_name=
    else
      _pp_name=$(pool_name "$_pp_pool")
      if glob_match "$_pp_name" '' '*[!a-z0-9]*'; then
        error "Invalid pool name '%s', only lowercase letters and digits are allowed" "$_pp_name"
      fi
      if glob_match "$_pp_seen" "* $_pp_name *"; then
        error "Pool %s is given more than once" "$_pp_name"
      fi
      _pp_seen="$_pp_seen$_pp_name "
      _pp_files=$(pool_files "$_pp_pool")
      if [ -z "$_pp_files" ]; then
        if glob_match "$_pp_pool" '*/*'; then
          error "No env file for pool %s at %s" "$_pp_name" "$_pp_pool"
        else
          error "No env file for pool %s, looked for krumiru.d/%s.env in %s" "$_pp_name" "$_pp_name" "$ORCHESTRATOR_PATH"
        fi
      fi
      while IFS= read -r _pp_file; do
        verbose "Reading env file of pool %s: %s" "$_pp_name" "$_pp_file"
        env_check "$_pp_file" RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET
      done <<EOF
$_pp_files
EOF
    fi
    # Logs of the subshell go to the stderr, its result to the descriptor 3.
    _pp_spec=$(pool_spec "$_pp_pool" "$_pp_name" 3>&1 >&2) || exit 1
    if [ -n "$_pp_name" ]; then
      debug "Plan: pool %s, from %s: %s runner(s), runtime %s" "$_pp_name" "$_pp_pool" "${_pp_spec%% *}" "${_pp_spec#* }"
    else
      debug "Plan: no pool: %s runner(s), runtime %s" "${_pp_spec%% *}" "${_pp_spec#* }"
    fi
    line_append _ORCHESTRATOR_PLAN "$_pp_spec $_pp_pool"
  done

  IFS=$_pp_ifs
  set "$_pp_glob"
  unset _pp_pools _pp_seen _pp_glob _pp_ifs _pp_pool _pp_name _pp_files _pp_file _pp_spec
}

pools_plan "$_pools"
unset _pools

# Total number of runner loops, across pools, and the runtimes in use, each
# once, for the cleanup.
total=0
runtimes=
while read -r count runtime _; do
  [ -n "$count" ] || continue
  total=$((total+count))
  if ! glob_match " $runtimes " "* $runtime *"; then
    runtimes="${runtimes:+"$runtimes "}$runtime"
  fi
done <<EOF
$_ORCHESTRATOR_PLAN
EOF
debug "Plan: %d runner loop(s) in all, runtimes: %s" "$total" "$runtimes"

# Create isolation mount point
if [ "$ORCHESTRATOR_ISOLATION" = 1 ]; then
  ORCHESTRATOR_ENVIRONMENT=$(mktemp -d)
  verbose "Creating $total isolated runner loops (using: $ORCHESTRATOR_ENVIRONMENT)"
else
  verbose "Creating $total insecure runner loops"
fi

trap cleanup EXIT
# Exit on signals, so the EXIT trap runs: dash does not run it when killed by a
# signal that is not trapped.
trap 'exit 130' INT
trap 'exit 143' TERM

# Pass essential variables, verbosity and log configuration to main runner
# script.
RUNNER_PREFIX=$ORCHESTRATOR_PREFIX
RUNNER_VERBOSE=$ORCHESTRATOR_VERBOSE
RUNNER_LOG=$ORCHESTRATOR_LOG
export RUNNER_PREFIX RUNNER_ENVIRONMENT RUNNER_VERBOSE RUNNER_LOG RUNNER_RUNTIME RUNNER_POOL

# Create runner loops in the background, pool after pool. Each loop will
# indefinitely create ephemeral runners. Looping is implemented in runner.sh,
# in the same directory as this script.
ORCHESTRATOR_PIDS=
n=0
# One plan line per pool, never globbed. Splitting happens once, before the
# loop: its body runs with the usual field splitting.
set -f
_ifs=$IFS; IFS=$KRUMIRU_NL
for line in $_ORCHESTRATOR_PLAN; do
  IFS=$_ifs
  # Split on the first two spaces only: the pool can be a path with spaces.
  count=${line%% *}; line=${line#* }
  runtime=${line%% *}; pool=${line#* }
  if [ "$pool" = "-" ]; then
    name=
  else
    name=$(pool_name "$pool")
    verbose "Creating $count runner loop(s) in pool $name, runtime: $runtime"
  fi
  for i in $(seq 1 "$count"); do
    n=$((n+1))
    # Identifier of the loop: its number, after the name of its pool and a dash,
    # if any. Pool names hold no dash, so identifiers never collide across pools.
    # The single pool keeps the identifiers, and names, of older versions.
    id=${name:+"${name}-"}${i}

    # Create a separate environment for each runner loop, to further isolate
    # runners from one another.
    if [ -n "${ORCHESTRATOR_ENVIRONMENT:-}" ]; then
      if [ -z "$name" ]; then
        RUNNER_ENVIRONMENT="$ORCHESTRATOR_ENVIRONMENT/${ORCHESTRATOR_PREFIX}-$(printf %.3d\\n "${i}")"
      else
        RUNNER_ENVIRONMENT="$ORCHESTRATOR_ENVIRONMENT/${ORCHESTRATOR_PREFIX}-${id}"
      fi
      if ! [ -d "$RUNNER_ENVIRONMENT" ]; then
        mkdir -p "$RUNNER_ENVIRONMENT"
      fi
    else
      RUNNER_ENVIRONMENT=""
    fi
    RUNNER_RUNTIME=$runtime
    RUNNER_POOL=$name

    # Launch a runner loop in the background and collect its PID in the
    # ORCHESTRATOR_PIDS variable. The subshell loads the env files of the pool,
    # quietly as problems were reported when collecting the pools, then is
    # replaced by the loop: its PID is the one of the loop.
    verbose "Creating runner loop $id"
    (
      if [ -n "$name" ]; then
        _log=$KRUMIRU_LOG
        KRUMIRU_LOG=-
        pool_load "$pool"
        KRUMIRU_LOG=$_log
      fi
      exec_exported RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET -- \
        "$ORCHESTRATOR_ROOTDIR/runner.sh" "$@" -- "$id"
    ) &
    ORCHESTRATOR_PIDS="${ORCHESTRATOR_PIDS:+"$ORCHESTRATOR_PIDS "}$!"

    # Wait for runner to be ready or have progressed somewhat before starting
    # the next one.
    if [ "$n" -lt "$total" ]; then
      # Wait for the runner token to be ready before starting the next runner,
      # or, at least, sleep for some time.
      if [ -n "${RUNNER_ENVIRONMENT:-}" ]; then
        wait_path -f "${RUNNER_ENVIRONMENT}/${id}-*.tkn" -1 5
        token=$(find_pattern "${RUNNER_ENVIRONMENT}/${id}-*.tkn")
        rm -f "$token"
        verbose "Removed token file $token"
      elif [ -n "$ORCHESTRATOR_SLEEP" ] && [ "$ORCHESTRATOR_SLEEP" -gt 0 ]; then
        debug "Sleeping for $ORCHESTRATOR_SLEEP seconds"
        sleep "$ORCHESTRATOR_SLEEP"
      fi
    fi
  done
done
IFS=$_ifs
set +f
unset _ifs

# shellcheck disable=SC2086 # We want to wait for all pids
waitpid $ORCHESTRATOR_PIDS
cleanup

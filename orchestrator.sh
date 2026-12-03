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

# shellcheck source=SCRIPTDIR/lib/common.sh
. "$ORCHESTRATOR_ROOTDIR/lib/common.sh"
# shellcheck source=SCRIPTDIR/lib/microvm.sh
. "$ORCHESTRATOR_ROOTDIR/lib/microvm.sh"

# Secrets go to runner.sh only, not to the commands run from here on, e.g.
# while reading the env files.
unexport RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET

# Colon-separated directories where to look for env files. Environment only.
: "${ORCHESTRATOR_PATH:="/etc:/usr/local/etc:${XDG_CONFIG_HOME:-"${HOME:+"$HOME/.config"}"}:${HOME:-}"}"

# Space-separated names of the env files to look for in each directory, later
# files override earlier ones. Environment only.
: "${ORCHESTRATOR_ENVFILES:="gh-runner-krunvm.env .gh-runner-krunvm.env"}"

# Read the env files before the defaults below, so these keep the values from
# the files. Options are not parsed yet: log as per the environment.
KRUNVM_RUNNER_LOG=${ORCHESTRATOR_LOG:-2}
KRUNVM_RUNNER_VERBOSE=${ORCHESTRATOR_VERBOSE:-0}
# Variables already set take precedence over the files: they come from the
# environment, secrets included once unexported, or are internal and never
# read, e.g. ORCHESTRATOR_ROOTDIR, which locates the runner.sh to run.
_env_skip="ORCHESTRATOR_PATH ORCHESTRATOR_ENVFILES ORCHESTRATOR_ROOTDIR ORCHESTRATOR_ENVIRONMENT ORCHESTRATOR_PIDS"
_env_skip="$_env_skip $(set | { grep -oE '^(ORCHESTRATOR|RUNNER)_[A-Za-z0-9_]*=' || true; } | tr -d = | tr '\n' ' ')"
# Split on colons and spaces only: directory and file names are never globbed.
set -f
_env_ifs=$IFS; IFS=:
for _env_dir in $ORCHESTRATOR_PATH; do
  IFS=$_env_ifs
  [ -n "$_env_dir" ] && [ -d "$_env_dir" ] || continue
  for _env_name in $ORCHESTRATOR_ENVFILES; do
    if [ -f "${_env_dir%/}/$_env_name" ]; then
      verbose "Reading env file: ${_env_dir%/}/$_env_name"
      env_check "${_env_dir%/}/$_env_name" RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET
      env_load "${_env_dir%/}/$_env_name" "$_env_skip" "RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET" \
        ORCHESTRATOR_ RUNNER_
    fi
  done
done
IFS=$_env_ifs
set +f
unset _env_skip _env_ifs _env_dir _env_name

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
: "${ORCHESTRATOR_VERBOSE:=0}"

# Where to send logs
: "${ORCHESTRATOR_LOG:=2}"

# Number of runners to create
: "${ORCHESTRATOR_RUNNERS:=1}"

# Prefix to use for the VM name. The VM name will be $ORCHESTRATOR_PREFIX-xxx.
# All VMs prefixed with this name will be deleted on exit.
: "${ORCHESTRATOR_PREFIX:="GH-runner"}"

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

# shellcheck disable=SC2034 # Used in sourced scripts
KRUNVM_RUNNER_DESCR="Run libkrun-based GitHub runners on a single host, arguments after -- go to runner.sh"


while getopts ":s:Il:n:p:R:Vvh" opt; do
  case "$opt" in
    s) # Number of seconds to sleep between microVM creation at start, when no isolation
      ORCHESTRATOR_SLEEP="$OPTARG";;
    I) # Turn off variables isolation (not recommended, security risk)
      ORCHESTRATOR_ISOLATION=0;;
    l) # Where to send logs
      ORCHESTRATOR_LOG="$OPTARG";;
    n) # Number of runners to create
      ORCHESTRATOR_RUNNERS="$OPTARG";;
    p) # Prefix to use for the VM name
      ORCHESTRATOR_PREFIX="$OPTARG";;
    R) # Runtime to use when managing microVMs, msb, podman+krun or krunvm. Empty==first available
      ORCHESTRATOR_RUNTIME="$OPTARG";;
    V) # Print version and exit
      printf %s\\n "$KRUNVM_RUNNER_VERSION"; exit 0;;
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
KRUNVM_RUNNER_LOG=$ORCHESTRATOR_LOG
KRUNVM_RUNNER_VERBOSE=$ORCHESTRATOR_VERBOSE

cleanup() {
  trap '' EXIT

  for pid in $ORCHESTRATOR_PIDS; do
    verbose "Killing runner loop $pid"
    kill "$pid" 2>/dev/null || true
  done
  verbose "Waiting for runners to die"
  # shellcheck disable=SC2086 # We want to wait for all pids
  waitpid $ORCHESTRATOR_PIDS

  while IFS= read -r vm; do
    if [ -n "$vm" ]; then
      verbose "Removing microVM $vm"
      microvm_delete "$vm"
    fi
  done <<EOF
$(microvm_list | grep -E "^${ORCHESTRATOR_PREFIX}-")
EOF

  if [ -n "${ORCHESTRATOR_ENVIRONMENT:-}" ]; then
    verbose "Removing isolation environment $ORCHESTRATOR_ENVIRONMENT"
    rm -rf "$ORCHESTRATOR_ENVIRONMENT"
  fi

  microvm_cleanup
}

# Pass the runtime to the microvm script
microvm_runtime "$ORCHESTRATOR_RUNTIME"

check_positive_number "$ORCHESTRATOR_RUNNERS" "Number of runners"

# Create isolation mount point
if [ "$ORCHESTRATOR_ISOLATION" = 1 ]; then
  ORCHESTRATOR_ENVIRONMENT=$(mktemp -d)
  verbose "Creating $ORCHESTRATOR_RUNNERS isolated runner loops (using: $ORCHESTRATOR_ENVIRONMENT)"
else
  verbose "Creating $ORCHESTRATOR_RUNNERS insecure runner loops"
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
RUNNER_RUNTIME=$ORCHESTRATOR_RUNTIME
export RUNNER_PREFIX RUNNER_ENVIRONMENT RUNNER_VERBOSE RUNNER_LOG RUNNER_RUNTIME

# Create runner loops in the background. One per runner. Each loop will
# indefinitely create ephemeral runners. Looping is implemented in runner.sh,
# in the same directory as this script.
for i in $(seq 1 "$ORCHESTRATOR_RUNNERS"); do
  # Create a separate environment for each runner loop, to further isolate
  # runners from one another.
  if [ -n "${ORCHESTRATOR_ENVIRONMENT:-}" ]; then
    RUNNER_ENVIRONMENT="$ORCHESTRATOR_ENVIRONMENT/${ORCHESTRATOR_PREFIX}-$(printf %.3d\\n "${i}")"
    if ! [ -d "$RUNNER_ENVIRONMENT" ]; then
      mkdir -p "$RUNNER_ENVIRONMENT"
    fi
  else
    RUNNER_ENVIRONMENT=""
  fi
  export RUNNER_ENVIRONMENT

  # Launch a runner loop in the background and collect its PID in the
  # ORCHESTRATOR_PIDS variable.
  verbose "Creating runner loop $i"
  exec_exported RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET -- \
    "$ORCHESTRATOR_ROOTDIR/runner.sh" "$@" -- "$i" &
  if [ "$i" = "1" ]; then
    ORCHESTRATOR_PIDS="$!"
  else
    ORCHESTRATOR_PIDS="$ORCHESTRATOR_PIDS $!"
  fi

  # Wait for runner to be ready or have progressed somewhat before starting
  # the next one.
  if [ "$i" -lt "$ORCHESTRATOR_RUNNERS" ]; then
    # Wait for the runner token to be ready before starting the next runner,
    # or, at least, sleep for some time.
    if [ -n "${RUNNER_ENVIRONMENT:-}" ]; then
      wait_path -f "${RUNNER_ENVIRONMENT}/${i}-*.tkn" -1 5
      token=$(find_pattern "${RUNNER_ENVIRONMENT}/${i}-*.tkn")
      rm -f "$token"
      verbose "Removed token file $token"
    elif [ -n "$ORCHESTRATOR_SLEEP" ] && [ "$ORCHESTRATOR_SLEEP" -gt 0 ]; then
      debug "Sleeping for $ORCHESTRATOR_SLEEP seconds"
      sleep "$ORCHESTRATOR_SLEEP"
    fi
  fi
done

# shellcheck disable=SC2086 # We want to wait for all pids
waitpid $ORCHESTRATOR_PIDS
cleanup

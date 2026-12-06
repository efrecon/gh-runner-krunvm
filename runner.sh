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
RUNNER_ROOTDIR=$( cd -P -- "$(dirname -- "$(command -v -- "$(abspath "$0")")")" && pwd -P )

# shellcheck disable=SC1090 # modules are checked on their own
for module in common env microvm; do
  . "$RUNNER_ROOTDIR/lib/$module.sh"
done

# Secrets reach the microVM through the env file or options only: keep them
# away from the commands run from here on, e.g. random_string, podman or msb.
unexport RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET

# Set NAME from the file at NAME_FILE, e.g. a Docker secret, before the defaults
# below. Options are not parsed yet: log as per the environment.
KRUMIRU_LOG=${RUNNER_LOG:-2}
KRUMIRU_VERBOSE=${RUNNER_VERBOSE:-0}
env_from_files "RUNNER_PAT RUNNER_TOKEN RUNNER_SECRET" RUNNER_

# Level of verbosity, the higher the more verbose. All messages are sent to the
# stderr.
: "${RUNNER_VERBOSE:=0}"

# Where to send logs
: "${RUNNER_LOG:=2}"

# Name of the OCI image (fully-qualified) to use. You need to have access.
: "${RUNNER_IMAGE:="ghcr.io/efrecon/krumiru-runner-ubuntu:latest"}"

# Seconds between resolutions of the image tag to the digest it points to at the
# registry, when using msb. 0 to resolve before every runner.
: "${RUNNER_REFRESH:="3600"}"

# Number of images (digests) of the repository to keep in the msb cache, when
# the image tag has moved. Older ones are removed, unless still in use. 0 to
# keep all.
: "${RUNNER_KEEP:="2"}"

# Memory to allocate to the VM (in MB). Regular runners use more than the
# default.
: "${RUNNER_MEMORY:="1024"}"

# Number of vCPUs to allocate to the VM. Regular runners use more than the
# default.
: "${RUNNER_CPUS:="2"}"

# DNS to use on the VM. This is the same as the default in krunvm.
: "${RUNNER_DNS:="1.1.1.1"}"

# Host->VM mount points, lines containing pairs of directory mappings separated
# by a colon.
: "${RUNNER_MOUNT:=""}"

# Name of top directory in VM where to host a copy of the root directory of this
# script. When this is set, the runner starter script from that directory will
# be used -- instead of the one already in the OCI image. This option is mainly
# usefull for development and testing.
: "${RUNNER_DIR:=""}"

# GitHub host, e.g. github.com or github.example.com
: "${RUNNER_GITHUB:="github.com"}"

# Group to attach the runner to
: "${RUNNER_GROUP:="Default"}"

# Comma separated list of labels to attach to the runner (good defaults will be used if empty)
: "${RUNNER_LABELS:=""}"

# Pool of the runner, added to its labels: lowercase letters and digits only.
# Set by the orchestrator, from the name of the pool, see ORCHESTRATOR_POOLS.
: "${RUNNER_POOL:=""}"

# Name of the user to run the runner as, defaults to root. User must exist.
: "${RUNNER_USER:="runner"}"

# Scope of the runner, one of: repo, org or enterprise
: "${RUNNER_SCOPE:="repo"}"

# Name of organisation, enterprise or repo to attach the runner to, when
# relevant scope.
: "${RUNNER_PRINCIPAL:=""}"

# PAT to acquire runner token with
: "${RUNNER_PAT:=""}"

# Should the runner auto-update
: "${RUNNER_UPDATE:="0"}"

# Prefix to use for the VM names. The VM name will be $RUNNER_PREFIX-xxx
: "${RUNNER_PREFIX:="krumiru"}"

# Location (at host) where to place environment files for each run.
: "${RUNNER_ENVIRONMENT:=""}"

# Should the runner be ephemeral, i.e. only run once. There is no CLI option for
# this, since the much preferred behaviour is to run ephemeral runners.
: "${RUNNER_EPHEMERAL:="1"}"

# Number of times to repeat the runner loop
: "${RUNNER_REPEAT:="-1"}"

# Secret to be used to request for loop end. Good default is a random string.
: "${RUNNER_SECRET:="$(random_string)"}"

# Lifetime of each runner, in seconds: terminate it after that long, and start
# a new one. Empty for never, the good default.
: "${RUNNER_TERMINATE:=""}"

# Runtime to use when managing microVMs.
: "${RUNNER_RUNTIME:=""}"


# shellcheck disable=SC2034 # Used in sourced scripts
KRUMIRU_DESCR="Create runners forever in microVMs, the identifier of the runner follows the options"


while getopts ":c:d:D:g:G:i:l:L:m:M:p:k:r:R:s:S:T:u:UVvh" opt; do
  case "$opt" in
    c) # Number of CPUs to allocate to the VM
      RUNNER_CPUS="$OPTARG";;
    d) # DNS server to use in VM
      RUNNER_DNS=$OPTARG;;
    D) # Local top VM directory where to host a copy of the root directory of this script (for dev and testing).
      RUNNER_DIR=$OPTARG;;
    g) # GitHub host, e.g. github.com or github.example.com
      RUNNER_GITHUB="$OPTARG";;
    G) # Group to attach the runner to
      RUNNER_GROUP="$OPTARG";;
    i) # Name of the OCI image (fully-qualified) to use. You need to have access.
      RUNNER_IMAGE="$OPTARG";;
    l) # Where to send logs
      RUNNER_LOG="$OPTARG";;
    L) # Comma separated list of labels to attach to the runner
      RUNNER_LABELS="$OPTARG";;
    m) # Memory to allocate to the VM
      RUNNER_MEMORY="$OPTARG";;
    M) # Mount local host directories into the VM <host dir>:<vm root dir>
      if [ -z "$RUNNER_MOUNT" ]; then
        RUNNER_MOUNT="$OPTARG"
      else
        RUNNER_MOUNT="$(printf %s\\n%s\\n "$RUNNER_MOUNT" "$OPTARG")"
      fi;;
    p) # Principal to authorise the runner for, name of repo, org or enterprise
      RUNNER_PRINCIPAL="$OPTARG";;
    k) # Lifetime of each runner in seconds, terminate it then and start a new one
      RUNNER_TERMINATE="$OPTARG";;
    r) # Number of times to repeat the runner loop
      RUNNER_REPEAT="$OPTARG";;
    R) # Runtime to use when managing microVMs: msb, podman+krun or krunvm. Empty==first available
      RUNNER_RUNTIME="$OPTARG";;
    s) # Scope of the runner, one of repo, org or enterprise
      RUNNER_SCOPE="$OPTARG";;
    S) # Secret to be used to request for loop end
      RUNNER_SECRET="$OPTARG";;
    T) # Authorization token at the GitHub API to acquire runner token with
      RUNNER_PAT="$OPTARG";;
    u) # User to run the runner as
      RUNNER_USER="$OPTARG";;
    U) # Turn on auto-updating of the runner
      RUNNER_UPDATE=1;;
    V) # Print version and exit
      printf %s\\n "$KRUMIRU_VERSION"; exit 0;;
    v) # Increase verbosity, will otherwise log on errors/warnings only
      RUNNER_VERBOSE=$((RUNNER_VERBOSE+1));;
    h) # Print help and exit
      usage 0 "RUNNER";;
    ?)
      usage 1;;
  esac
done
shift $((OPTIND-1))

# Pass logging configuration and level to imported scripts
# shellcheck disable=SC2034 # Used in sourced scripts
KRUMIRU_LOG=$RUNNER_LOG KRUMIRU_VERBOSE=$RUNNER_VERBOSE
loop=${1:-"0"}
if [ -n "${loop:-}" ]; then
  KRUMIRU_BIN=$(basename "$0")
  KRUMIRU_BIN="${KRUMIRU_BIN%.sh}-$loop"
fi

# Name of the root directory in the VM where to map environment and
# synchronisation files.
RUNNER_VM_ENVDIR="_environment"

[ -z "$RUNNER_PAT" ] && error "You need to specify a PAT to acquire the runner token with"
check_positive_number "$RUNNER_CPUS" "Number of vCPUs"
check_positive_number "$RUNNER_MEMORY" "Memory (in MB)"
check_number "$RUNNER_REFRESH" "Image refresh period (in seconds)"
check_number "$RUNNER_KEEP" "Number of images to keep"
if [ -n "$RUNNER_TERMINATE" ]; then
  check_positive_number "$RUNNER_TERMINATE" "Runner lifetime (in seconds)"
fi
if glob_match "$RUNNER_POOL" '*[!a-z0-9]*'; then
  error "Invalid pool name '%s', only lowercase letters and digits are allowed" "$RUNNER_POOL"
fi

# Decide which runner.sh implementation (this is the "entrypoint" of the
# microVM) to use: the one from the mount point, or the built-in one.
if [ -z "$RUNNER_DIR" ]; then
  RUNNER_ENTRYPOINT=/opt/krumiru/bin/entrypoint.sh
else
  check_command "${RUNNER_ROOTDIR}/docker/runner/entrypoint.sh"
  RUNNER_ENTRYPOINT=${RUNNER_DIR%/}/docker/runner/entrypoint.sh
fi

# Pass the runtime to the microvm script
microvm_runtime "$RUNNER_RUNTIME"


# Call the microvm_run function with the necessary arguments to start a runner
vm_run() {
  _id=$1;  # Remember the ID for later

  # First prepare the arguments that will be sent to the entrypoint.sh script.
  # When an isolation environment can be constructed, create such a file and
  # pass all relevant content through the file -- and point to the environment
  # file that was created. Whenever this isn't possible, pass all relevant
  # options one-by-one.
  if [ -n "$RUNNER_ENVIRONMENT" ]; then
    # Create an env file with most of the RUNNER_ variables. This works because
    # the `runner.sh` script that will be called uses the same set of variables.
    verbose "Creating isolation environment ${RUNNER_ENVIRONMENT}/${_id}.env"
    # By name, as values can span several lines of the output of set.
    for varname in $(env_names RUNNER_); do
      if ! glob_match "$varname" \
          '*ROOTDIR*' '*ENVIRONMENT*' '*IMAGE*' '*MEMORY*' '*CPUS*' '*DNS*' '*MOUNT*' '*DIR*' '*PREFIX*'; then
        env_assign "$varname" >> "${RUNNER_ENVIRONMENT}/${_id}.env"
      fi
    done

    # Pass the location of the env. file to the runner script
    set -- -E "/${RUNNER_VM_ENVDIR}/${_id}.env"

    # Also pass the location of a file that will contain the token.
    set -- -k "/${RUNNER_VM_ENVDIR}/${_id}.tkn" "$@"
  else
    set -- \
        -g "$RUNNER_GITHUB" \
        -G "$RUNNER_GROUP" \
        -i "$_id" \
        -l "$RUNNER_LOG" \
        -L "$RUNNER_LABELS" \
        -p "$RUNNER_PRINCIPAL" \
        -s "$RUNNER_SCOPE" \
        -S "$RUNNER_SECRET" \
        -T "$RUNNER_PAT" \
        -u "$RUNNER_USER"
    if [ -n "$RUNNER_POOL" ]; then
      set -- -P "$RUNNER_POOL" "$@"
    fi
    if is_true "$RUNNER_EPHEMERAL"; then
      set -- -e "$@"
    fi
    for _ in $(seq 1 "$RUNNER_VERBOSE"); do
      set -- -v "$@"
    done
  fi

  # Add image to create from
  set -- -- "$RUNNER_IMAGE_RUN" "$@"

  # Create the VM used for orchestration. Add -v (volumes) options for all
  # necessary mappings, i.e. inheritance of "live" code, environment isolation
  # and all requested mount points.
  set -- \
    -c "$RUNNER_CPUS" \
    -m "$RUNNER_MEMORY" \
    -d "$RUNNER_DNS" \
    -n "${RUNNER_PREFIX}-$_id" \
    -e "$RUNNER_ENTRYPOINT" \
    "$@"
  if [ -n "${RUNNER_DIR:-}" ]; then
    set -- -v "${RUNNER_ROOTDIR}:${RUNNER_DIR}" "$@"
  fi
  if [ -n "${RUNNER_ENVIRONMENT:-}" ]; then
    set -- -v "${RUNNER_ENVIRONMENT}:/${RUNNER_VM_ENVDIR}" "$@"
  fi
  if [ -n "$RUNNER_MOUNT" ]; then
    while IFS= read -r mount || [ -n "$mount" ]; do
      if [ -n "$mount" ]; then
        set -- -v "$mount" "$@"
      fi
    done <<EOF
$(printf %s\\n "$RUNNER_MOUNT")
EOF
  fi

  trace "Running microVM with: $*"
  # Run in the background and wait: a trapped signal interrupts wait at once,
  # whereas it would only be handled once a command in the foreground ends,
  # i.e. the microVM. The EXIT trap then terminates the microVM.
  microvm_run "$@" &
  _vm_pid=$!
  _status=0
  wait "$_vm_pid" || _status=$?
  _vm_pid=
  # A microVM stopped by the lifetime timer ends with an error, e.g. 143 for
  # podman: this is expected, and must not end the loop. The marker only tells
  # that the timer started to stop it: the timer, whose last command is
  # vm_terminate, confirms it stopped it by succeeding. Wait for it, it might
  # still be stopping the microVM. Its failure is a failure of the runner.
  if [ -n "${RUNNER_TIMERDIR:-}" ] && [ -f "${RUNNER_TIMERDIR}/${_id}" ]; then
    rm -f "${RUNNER_TIMERDIR}/${_id}"
    _timer_status=0
    if [ -n "${RUNNER_TIMER:-}" ]; then
      wait "$RUNNER_TIMER" || _timer_status=$?
      RUNNER_TIMER=
    fi
    if [ "$_timer_status" != 0 ]; then
      warn "Could not stop runner $_id at the end of its lifetime, status: $_timer_status"
      if [ "$_status" = 0 ]; then _status=$_timer_status; fi
    elif [ "$_status" != 0 ]; then
      debug "Runner $_id stopped at the end of its lifetime, status: $_status"
      _status=0
    fi
  fi
  return "$_status"
}


vm_delete() {
  # This is just a safety measure, the runner script should already have deleted
  # the environment
  if [ -n "$RUNNER_ENVIRONMENT" ] && [ -f "${RUNNER_ENVIRONMENT}/${1}.env" ]; then
    warn "Removing isolation environment ${RUNNER_ENVIRONMENT}/${1}.env"
    rm -f "${RUNNER_ENVIRONMENT}/${1}.env"
  fi
  # Not grep -q: exiting early could kill microvm_list with SIGPIPE, and fail
  # the pipeline under pipefail.
  if microvm_list | grep -E "^${RUNNER_PREFIX}-$1" >/dev/null; then
    verbose "Removing microVM '${RUNNER_PREFIX}-$1'"
    microvm_delete "${RUNNER_PREFIX}-$1"
  fi
}

# Write the secret to the request file passed as an argument, e.g. .trm or .xpr,
# for the entrypoint to read. Write to a temporary file in the same directory,
# then rename it: the entrypoint polls for the file, and would otherwise read an
# empty or partial secret, and discard the request.
request() {
  _tmp="$(dirname "$1")/.$(basename "$1").$$"
  printf %s\\n "$RUNNER_SECRET" > "$_tmp"
  mv -f "$_tmp" "$1"
}

vm_terminate() {
  # Request for termination through .trm file, whenever possible. Otherwise,
  # just stop the VM.
  if [ -n "$RUNNER_ENVIRONMENT" ] \
      && [ -f "${RUNNER_ENVIRONMENT}/${1}.tkn" ] \
      && [ -n "${RUNNER_SECRET:-}" ]; then
    verbose "Requesting termination via ${RUNNER_ENVIRONMENT}/${1}.trm"
    request "${RUNNER_ENVIRONMENT}/${1}.trm"
    microvm_wait "${RUNNER_PREFIX}-$1"
  else
    microvm_stop "${RUNNER_PREFIX}-$1"
  fi
}


# Terminate the runner which identifier is passed as an argument after
# RUNNER_TERMINATE seconds. Run in the background, see RUNNER_TIMER. With an
# isolation environment, ask the entrypoint to stop the runner once idle, so
# that a job is not cancelled, through the .xpr file. Otherwise, stop the
# microVM, job or not: mark the runner first, see vm_run.
terminate_after() {
  sleep "$RUNNER_TERMINATE"
  if [ -n "$RUNNER_ENVIRONMENT" ]; then
    verbose "Runner $1 has run for $RUNNER_TERMINATE seconds, terminating it once idle"
    request "${RUNNER_ENVIRONMENT}/${1}.xpr"
  else
    verbose "Runner $1 has run for $RUNNER_TERMINATE seconds, terminating it"
    : > "${RUNNER_TIMERDIR}/$1"
    vm_terminate "$1"
  fi
}

# Cancel the termination timer, if any. kill_background only signals it while
# it is a child of this script: it might have ended long ago, e.g. after
# requesting the end of a busy runner, and its PID been reused.
cancel_timer() {
  if [ -n "${RUNNER_TIMER:-}" ]; then
    kill_background "$RUNNER_TIMER"
    RUNNER_TIMER=
  fi
}

cleanup() {
  trap '' EXIT
  cancel_timer

  if [ -n "${RUNNER_ID:-}" ]; then
    vm_terminate "$RUNNER_ID"
    # The microVM runs in the background, see vm_run. Now that it has been
    # terminated, wait for that process to end, at most 30 seconds, so it
    # does not outlive this script, e.g. printing after it has exited.
    if [ -n "${_vm_pid:-}" ]; then
      ( sleep 30; kill "$_vm_pid" 2>/dev/null ) &
      _watchdog=$!
      wait "$_vm_pid" 2>/dev/null || true
      kill_background "$_watchdog"
    fi
    vm_delete "$RUNNER_ID"
  fi

  if [ -n "${RUNNER_TIMERDIR:-}" ]; then
    rm -rf "$RUNNER_TIMERDIR"
  fi
  microvm_cleanup
}

trap cleanup EXIT
# Exit on signals, so the EXIT trap runs: dash does not run it when killed by a
# signal that is not trapped, e.g. TERM from the orchestrator.
trap 'exit 130' INT
trap 'exit 143' TERM

# Where the termination timers mark the runners they stop, see vm_run. Not in
# the isolation environment: it is shared with the microVMs. Created once the
# EXIT trap removes it.
if [ -n "$RUNNER_TERMINATE" ]; then
  RUNNER_TIMERDIR=$(mktemp -d)
fi


iteration=0
# Image (reference) to run, and when it was last resolved, see RUNNER_REFRESH.
RUNNER_IMAGE_RUN=$RUNNER_IMAGE
resolved=
# Image for which old images were last removed, see RUNNER_KEEP.
pruned=
while true; do
  # msb never refreshes a cached tag: run the image by its digest, resolved
  # from time to time, so new versions of the tag get downloaded.
  if [ "$KRUMIRU_RUNTIME" = "msb" ]; then
    now=$(date +%s)
    if [ -z "$resolved" ] || [ "$((now - resolved))" -ge "$RUNNER_REFRESH" ]; then
      image=$(microvm_resolve "$RUNNER_IMAGE")
      if [ "$image" != "$RUNNER_IMAGE_RUN" ]; then
        verbose "Running $RUNNER_IMAGE as $image"
      fi
      RUNNER_IMAGE_RUN=$image
      # Only wait for the next refresh period when resolution succeeded, i.e.
      # retry before next runner when falling back to the (cached) tag.
      if glob_match "$image" '*@sha256:*'; then
        resolved=$now
      fi
    fi
  fi

  # Prefetch, since this might take time and we want to be ready to count away
  # download time from the termination setting.
  microvm_pull "$RUNNER_IMAGE_RUN"

  # Once a new image has been pulled, remove old ones, keeping the latest.
  # Failing to list images is not an error: pruning is retried at next loop.
  if [ "$RUNNER_IMAGE_RUN" != "$pruned" ] && microvm_prune "$RUNNER_IMAGE_RUN" "$RUNNER_KEEP"; then
    pruned=$RUNNER_IMAGE_RUN
  fi

  RUNNER_ID="${loop}-$(random_string)"

  # Terminate the runner in xx seconds, the loop then starts a new one. This
  # keeps runners waiting for jobs "warm" and actualised (as per the pull
  # above), and is used for demo purposes. Start the timer once the identifier
  # of the runner is known, and cancel it when the runner ends before.
  if [ -n "$RUNNER_TERMINATE" ]; then
    verbose "Terminating runner in $RUNNER_TERMINATE seconds"
    terminate_after "$RUNNER_ID" &
    RUNNER_TIMER=$!
  fi

  vm_run "${RUNNER_ID}"
  cancel_timer
  vm_delete "${RUNNER_ID}"
  # Remember the ID for the break file check below.
  last_id=$RUNNER_ID
  RUNNER_ID=

  if [ -n "$RUNNER_ENVIRONMENT" ]; then
    brkfile="${RUNNER_ENVIRONMENT}/${last_id}.brk"
    # Remove a lifetime request the runner ended before handling.
    rm -f "${RUNNER_ENVIRONMENT}/${last_id}.xpr"
    if [ -f "$brkfile" ]; then
      break=$(cat "$brkfile")
      rm -f "$brkfile"
      if [ "$break" = "$RUNNER_SECRET" ]; then
        verbose "Break file found, stopping runner loop"
        break
      else
        warn "Break file found at $brkfile, but it does not match the secret"
      fi
    fi
  fi

  # After the break file check, so it is consumed for the last runner too.
  if [ "$RUNNER_REPEAT" -gt 0 ]; then
    iteration=$((iteration+1))
    if [ "$iteration" -ge "$RUNNER_REPEAT" ]; then
      verbose "Reached maximum number of iterations ($RUNNER_REPEAT)"
      break
    fi
  fi
done

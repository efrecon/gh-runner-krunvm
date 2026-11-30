#!/bin/sh

# This implements an API to manage microVMs using msb (microsandbox), krunvm
# and podman.


# Runtime to use for microVMs: msb, podman+krun, krunvm. When empty, it will be
# automatically selected, in that order of preference.
: "${KRUNVM_RUNNER_RUNTIME:=""}"

# Network profile passed to `msb run --net` when using the msb runtime. The
# default, public, only lets (possibly untrusted) jobs reach the public
# internet. Use e.g. public,private to also reach LAN hosts, or all to also
# reach the host itself.
: "${KRUNVM_RUNNER_MSB_NET:="public"}"

# Seconds to wait for a sandbox to stop gracefully before killing it, when
# using the msb runtime. Same as the podman default.
: "${KRUNVM_RUNNER_MSB_STOP_TIMEOUT:="10"}"

# Directory used for VM->PID mapping when using krunvm
: "${KRUNVM_RUNNER_STORAGE:=""}"

# Run krunvm with the provided arguments, behind a buildah unshare.
run_krunvm() {
  debug "Running krunvm $*"
  buildah unshare krunvm "$@"
}

_podman_runtime() {
  _runtime=${KRUNVM_RUNNER_RUNTIME#podman+}
  [ -z "$_runtime" ] && _runtime="krun"
  printf %s\\n "$_runtime"
}


# Automatically select a microVM runtime based on the available commands. Set
# the KRUNVM_RUNNER_RUNTIME variable.
_microvm_runtime_auto() {
  if check_command -s -- msb; then
    KRUNVM_RUNNER_RUNTIME="msb"
  elif check_command -s -- krun; then
    check_command podman
    KRUNVM_RUNNER_RUNTIME="podman+krun"
  elif check_command -s -- krunvm; then
    check_command buildah
    KRUNVM_RUNNER_RUNTIME="krunvm"
  else
    error "No suitable runtime found. Please install 'msb', 'krun' or 'krunvm'"
  fi
  info "Automatically selected $KRUNVM_RUNNER_RUNTIME to handle microVMs"
}


# Set the microVM runtime to use. When no argument is provided, it will try to
# automatically detect it based on the available commands.
# shellcheck disable=SC2120
microvm_runtime() {
  # Pick runtime provided as an argument, when available.
  [ "$#" -gt 0 ] && KRUNVM_RUNNER_RUNTIME="$1"

  # When no runtime is provided, try to auto-detect it.
  [ -z "${KRUNVM_RUNNER_RUNTIME:-""}" ] && _microvm_runtime_auto

  # Enforce podman+krun as soon as anything starting podman is provided.
  [ "${KRUNVM_RUNNER_RUNTIME#podman}" != "$KRUNVM_RUNNER_RUNTIME" ] && KRUNVM_RUNNER_RUNTIME="podman+krun"

  # Check if the runtime is valid.
  case "$KRUNVM_RUNNER_RUNTIME" in
    msb)
      check_command msb
      ;;
    podman*)
      check_command podman
      check_command "$(_podman_runtime)"
      ;;
    krunvm)
      check_command krunvm
      check_command buildah
      if [ -z "$KRUNVM_RUNNER_STORAGE" ]; then
        KRUNVM_RUNNER_STORAGE="$(mktemp -d)"
      fi
      ;;
    *)
      error "Unknown microVM runtime: $KRUNVM_RUNNER_RUNTIME"
      ;;
  esac
}


# List all microVMs.
microvm_list() {
  [ -z "$KRUNVM_RUNNER_RUNTIME" ] && microvm_runtime
  case "$KRUNVM_RUNNER_RUNTIME" in
    podman*)
      podman ps -a --format "{{.Names}}"
      ;;
    msb)
      msb list -q
      ;;
    krunvm)
      run_krunvm list
      ;;
  esac
}


# Translate a podman-style mount specification, SRC:DEST[:OPTIONS], into one
# acceptable by msb. msb accepts ro and rw, but rejects the SELinux relabelling
# options z and Z, which are dropped. msb reads a SRC that is not a path as a
# named volume: relative SRCs that exist on the host are made absolute.
_msb_volume() {
  _src=${1%%:*}
  _rest=${1#*:}
  case "$_src" in
    /*) ;;
    *)
      if [ -e "$_src" ]; then
        _src="$(pwd -P)/${_src#./}"
      else
        warn "Mount source '$_src' is not a host path, msb will use it as a named volume"
      fi
      ;;
  esac
  _dst=${_rest%%:*}
  _opts=
  if [ "$_rest" != "$_dst" ]; then
    for _opt in $(printf %s\\n "${_rest#*:}" | tr ',' ' '); do
      case "$_opt" in
        z|Z) debug "Dropping unsupported mount option '$_opt' for msb";;
        *) _opts="${_opts:+"${_opts},"}$_opt";;
      esac
    done
  fi
  printf %s:%s%s\\n "$_src" "$_dst" "${_opts:+":$_opts"}"
}


_krunvm_create() {
  KRUNVM_RUNNER_IMAGE=$1
  verbose "Creating microVM '${KRUNVM_RUNNER_NAME}', $KRUNVM_RUNNER_CPUS vCPUs, ${KRUNVM_RUNNER_MEM}M memory"
  # Note: reset arguments!
  set -- \
    --cpus "$KRUNVM_RUNNER_CPUS" \
    --mem "$KRUNVM_RUNNER_MEM" \
    --dns "$KRUNVM_RUNNER_DNS" \
    --name "$KRUNVM_RUNNER_NAME"
  if [ -n "$KRUNVM_RUNNER_VOLS" ]; then
    while IFS= read -r mount || [ -n "$mount" ]; do
      if [ -n "$mount" ]; then
        set -- "$@" --volume "$mount"
      fi
    done <<EOF
$(printf %s\\n "$KRUNVM_RUNNER_VOLS")
EOF
  fi
  run_krunvm create "$KRUNVM_RUNNER_IMAGE" "$@"
}


microvm_run() {
  [ -z "$KRUNVM_RUNNER_RUNTIME" ] && microvm_runtime

  OPTIND=1
  KRUNVM_RUNNER_CPUS=0
  KRUNVM_RUNNER_MEM=0
  KRUNVM_RUNNER_DNS="1.1.1.1"
  KRUNVM_RUNNER_NAME=""
  KRUNVM_RUNNER_VOLS=""
  KRUNVM_RUNNER_ENTRYPOINT=""
  while getopts "c:d:e:m:n:v:-" _opt; do
    case "$_opt" in
      c) # Number of CPUs
        KRUNVM_RUNNER_CPUS="$OPTARG";;
      d) # DNS Server
        KRUNVM_RUNNER_DNS="$OPTARG";;
      e) # Entrypoint
        KRUNVM_RUNNER_ENTRYPOINT="$OPTARG";;
      m) # Memory in Mb
        KRUNVM_RUNNER_MEM="$OPTARG";;
      n) # Name of container/VM
        KRUNVM_RUNNER_NAME="$OPTARG";;
      v) # Volumes to mount
        if [ -z "$KRUNVM_RUNNER_VOLS" ]; then
          KRUNVM_RUNNER_VOLS="$OPTARG"
        else
          KRUNVM_RUNNER_VOLS="$(printf %s\\n%s\\n "$KRUNVM_RUNNER_VOLS" "$OPTARG")"
        fi;;
      -) # End of options, everything after is the image and arguments to run
        break;;
      ?)
        error "$_opt is an unrecognised option";;
    esac
  done
  shift $((OPTIND-1))
  if [ "$#" -lt 1 ]; then
    error "No image specified"
  fi
  [ -z "$KRUNVM_RUNNER_NAME" ] && error "No name specified for microVM"

  case "$KRUNVM_RUNNER_RUNTIME" in
    msb)
      _image=$1
      shift
      # Note: reset arguments! Image and entrypoint arguments come last, the
      # arguments after -- are passed to the overridden entrypoint.
      set -- \
        --name "$KRUNVM_RUNNER_NAME" \
        --no-stdin \
        --dns-nameserver "$KRUNVM_RUNNER_DNS" \
        --net "$KRUNVM_RUNNER_MSB_NET" \
        --entrypoint "$KRUNVM_RUNNER_ENTRYPOINT" \
        "$_image" \
        -- \
        "$@"
      if [ "$KRUNVM_RUNNER_MEM" != "0" ]; then
        set -- --memory "${KRUNVM_RUNNER_MEM}M" "$@"
      fi
      if [ "$KRUNVM_RUNNER_CPUS" != "0" ]; then
        set -- --cpus "$KRUNVM_RUNNER_CPUS" "$@"
      fi
      if [ -n "$KRUNVM_RUNNER_VOLS" ]; then
        while IFS= read -r mount || [ -n "$mount" ]; do
          if [ -n "$mount" ]; then
            set -- --volume "$(_msb_volume "$mount")" "$@"
          fi
        done <<EOF
$(printf %s\\n "$KRUNVM_RUNNER_VOLS")
EOF
      fi
      verbose "Starting sandbox '${KRUNVM_RUNNER_NAME}' with entrypoint $KRUNVM_RUNNER_ENTRYPOINT"
      trace "Running: msb run $*"
      msb run "$@"
      ;;
    podman*)
      set -- \
        --runtime "$(_podman_runtime)" \
        --rm \
        --tty \
        --name "$KRUNVM_RUNNER_NAME" \
        --cpus "$KRUNVM_RUNNER_CPUS" \
        --memory "${KRUNVM_RUNNER_MEM}m" \
        --dns "$KRUNVM_RUNNER_DNS" \
        --entrypoint "$KRUNVM_RUNNER_ENTRYPOINT" \
        "$@"
      if [ -n "$KRUNVM_RUNNER_VOLS" ]; then
        while IFS= read -r mount || [ -n "$mount" ]; do
          if [ -n "$mount" ]; then
            if [ -z "$(printf %s\\n "$mount"|cut -d ':' -f 3)" ]; then
              set -- --volume "${mount}:Z,rw" "$@"
            else
              set -- --volume "${mount}" "$@"
            fi
          fi
        done <<EOF
$(printf %s\\n "$KRUNVM_RUNNER_VOLS")
EOF
      fi
      verbose "Starting container '${KRUNVM_RUNNER_NAME}' with entrypoint $KRUNVM_RUNNER_ENTRYPOINT"
      trace "Running: podman run $*"
      podman run "$@"
      ;;
    krunvm)
      _krunvm_create "$1"
      shift

      verbose "Starting microVM '${KRUNVM_RUNNER_NAME}' with entrypoint $KRUNVM_RUNNER_ENTRYPOINT"
      optstate=$(set +o)
      set -m; # Disable job control
      run_krunvm start "$KRUNVM_RUNNER_NAME" "$KRUNVM_RUNNER_ENTRYPOINT" -- "$@" </dev/null &
      KRUNVM_RUNNER_PID=$!
      eval "$optstate"; # Restore options
      printf %d\\n "$KRUNVM_RUNNER_PID" > "${KRUNVM_RUNNER_STORAGE}/${KRUNVM_RUNNER_NAME}.pid"
      verbose "Started microVM '$KRUNVM_RUNNER_NAME' with PID $KRUNVM_RUNNER_PID"
      wait "$KRUNVM_RUNNER_PID"
      KRUNVM_RUNNER_PID=
      ;;
    *)
      error "Unknown microVM runtime: $KRUNVM_RUNNER_RUNTIME"
      ;;
  esac
}


microvm_wait() {
  [ -z "$KRUNVM_RUNNER_RUNTIME" ] && microvm_runtime

  if [ "$#" -lt 1 ]; then
    error "No name specified"
  fi

  case "$KRUNVM_RUNNER_RUNTIME" in
    msb)
      msb wait "$1";;
    podman*)
      podman wait "$1";;
    krunvm)
      KRUNVM_RUNNER_PID=$(cat "${KRUNVM_RUNNER_STORAGE}/$1.pid")
      if [ -n "$KRUNVM_RUNNER_PID" ]; then
        # shellcheck disable=SC2046 # We want to wait for all children
        waitpid $(ps_tree "$KRUNVM_RUNNER_PID"|tac)
        KRUNVM_RUNNER_PID=
      fi
      ;;
    *)
      error "Unknown microVM runtime: $KRUNVM_RUNNER_RUNTIME"
      ;;
  esac
}


# NOTE: we won't be using this much, since we terminate through the .trm file in most cases.
microvm_stop() {
  [ -z "$KRUNVM_RUNNER_RUNTIME" ] && microvm_runtime

  if [ "$#" -lt 1 ]; then
    error "No name specified"
  fi

  case "$KRUNVM_RUNNER_RUNTIME" in
    msb)
      # Without a timeout, msb stop waits forever. Give the sandbox the same
      # grace period as podman, then kill it.
      if ! msb stop -t "$KRUNVM_RUNNER_MSB_STOP_TIMEOUT" "$1"; then
        warn "Sandbox '$1' did not stop within ${KRUNVM_RUNNER_MSB_STOP_TIMEOUT}s, killing it"
        msb stop -f "$1"
      fi;;
    podman*)
      # TODO: Specify how long to wait between TERM and KILL?
      podman stop "$1";;
    krunvm)
      KRUNVM_RUNNER_PID=$(cat "${KRUNVM_RUNNER_STORAGE}/$1.pid")
      if [ -n "$KRUNVM_RUNNER_PID" ]; then
        kill_tree "$KRUNVM_RUNNER_PID"
        # shellcheck disable=SC2046 # We want to wait for all children
        microvm_wait "$1"
        rm -f "${KRUNVM_RUNNER_STORAGE}/$1.pid" || true
      fi
      ;;
    *)
      error "Unknown microVM runtime: $KRUNVM_RUNNER_RUNTIME"
      ;;
  esac
}

microvm_delete() {
  [ -z "$KRUNVM_RUNNER_RUNTIME" ] && microvm_runtime

  if [ "$#" -lt 1 ]; then
    error "No name specified"
  fi

  case "$KRUNVM_RUNNER_RUNTIME" in
    msb)
      verbose "Removing sandbox '$1'"
      msb remove -f "$1";;
    podman*)
      verbose "Removing container '$1'"
      podman rm -f "$1";;
    krunvm)
      verbose "Removing microVM '$1'"
      run_krunvm delete "$1"
      ;;
    *)
      error "Unknown microVM runtime: $KRUNVM_RUNNER_RUNTIME"
      ;;
  esac
}

microvm_pull() {
  [ -z "$KRUNVM_RUNNER_RUNTIME" ] && microvm_runtime

  if [ "$#" -lt 1 ]; then
    error "No image name specified"
  fi

  verbose "Pulling image(s) '$*'"
  case "$KRUNVM_RUNNER_RUNTIME" in
    msb)
      # msb pull takes a single reference. Fail on the first error, as podman.
      for _img; do
        msb pull "$_img" || return
      done;;
    podman*)
      podman pull "$@";;
    krunvm)
      buildah pull "$@";;
    *)
      error "Unknown microVM runtime: $KRUNVM_RUNNER_RUNTIME"
      ;;
  esac
}

microvm_cleanup() {
  # Use if/then: a bare `[ ] && rm` would return non-zero when there is no
  # storage (podman runtime), and become the exit code of the calling scripts.
  if [ -n "$KRUNVM_RUNNER_STORAGE" ]; then
    rm -rf "$KRUNVM_RUNNER_STORAGE"
  fi
}

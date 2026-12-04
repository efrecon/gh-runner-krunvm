#!/bin/sh

# Unit tests for lib/microvm.sh, against the fake podman in tests/fixtures/bin.
# Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# shellcheck disable=SC1090 # modules are checked on their own
for module in common microvm; do
  . "$REPO_ROOTDIR/lib/$module.sh"
done

# Prepend the fake msb to the PATH
use_fake_msb() {
  PATH="$TESTS_ROOTDIR/fixtures/msb:$PATH"
}

test_runtime_autodetects_msb() {
  use_fake_msb
  KRUNVM_RUNNER_RUNTIME=
  microvm_runtime ""
  assert_eq "msb" "$KRUNVM_RUNNER_RUNTIME"
}

test_runtime_autodetects_podman_krun() {
  # Restrict the PATH to the fixtures and the few host tools the detection
  # needs, so that a real msb installed on the host is not picked up.
  mkdir -p "$TEST_TMP/bin"
  ln -s "$(command -v tr)" "$TEST_TMP/bin/tr"
  _path=$PATH
  PATH="$TESTS_ROOTDIR/fixtures/bin:$TEST_TMP/bin"
  KRUNVM_RUNNER_RUNTIME=
  microvm_runtime ""
  PATH=$_path
  assert_eq "podman+krun" "$KRUNVM_RUNNER_RUNTIME"
}

test_runtime_accepts_msb() {
  use_fake_msb
  microvm_runtime "msb"
  assert_eq "msb" "$KRUNVM_RUNNER_RUNTIME"
}

test_run_builds_msb_command() {
  use_fake_msb
  microvm_runtime msb
  microvm_run -n vm -c 2 -m 512 -d 9.9.9.9 -e /ep -v /a:/b -v /c:/d:ro -- img -x y
  # Create an idle sandbox, run the entrypoint as a detached job, recording its
  # PID, follow its output, get its state and exit status, then stop the
  # sandbox. Checks that the sandbox runs (inspect) are left out.
  # shellcheck disable=SC2016 # Literal command line, as logged
  assert_eq 'create --name vm --dns-nameserver 9.9.9.9 --net public --cpus 2 --memory 512M --volume /a:/b --volume /c:/d:ro img
exec -d --no-stdin vm -- sh -c echo "$$" > "$0" && exec "$@" /run/gh-runner-krunvm.pid /ep -x y
logs -f --job job_fake vm
jobs -a --format json vm
jobs -a --format json vm
stop -f vm' "$(grep -v '^inspect ' "$TEST_TMP/msb.log")"
  assert_eq "vm" "$(cat "$TEST_TMP/msb.state")"
}

test_run_msb_relays_entrypoint_output_and_status() {
  use_fake_msb
  microvm_runtime msb
  FAKE_MSB_EXEC_STATUS=3
  export FAKE_MSB_EXEC_STATUS
  status=0
  microvm_run -n vm -e /ep -- img a b > "$TEST_TMP/out" || status=$?
  assert_eq 3 "$status" "exit status of the entrypoint"
  assert_contains "$TEST_TMP/out" "/run/gh-runner-krunvm.pid /ep a b"
  assert_contains "$TEST_TMP/msb.log" "stop -f vm" "sandbox stopped even on failure"
}

# return only takes 0-255: a larger exit code must not wrap to a success.
test_run_msb_fails_on_exit_codes_above_255() {
  use_fake_msb
  FAKE_MSB_EXEC_STATUS=256
  export FAKE_MSB_EXEC_STATUS
  status=0
  microvm_run -n vm -e /ep -- img > /dev/null 2>&1 || status=$?
  assert_eq 1 "$status" "exit code 256 of the entrypoint"
}

# msb logs interrupted, e.g. ctrl+c: the entrypoint still runs, and must be
# left to the caller to terminate (microvm_stop), so it can clean up.
test_run_msb_leaves_running_entrypoint_when_interrupted() {
  use_fake_msb
  microvm_runtime msb
  FAKE_MSB_LOGS_STATUS=130
  export FAKE_MSB_LOGS_STATUS
  # The entrypoint of the job keeps running.
  printf 'vm\n' > "$TEST_TMP/msb.entrypoint"
  status=0
  microvm_run -n vm -e /ep -- img > /dev/null || status=$?
  assert_eq 130 "$status" "status of the interrupted msb logs"
  assert_not_contains "$TEST_TMP/msb.log" "stop " "entrypoint must get the chance to clean up"
  assert_eq "vm" "$(cat "$TEST_TMP/msb.entrypoint")"
}

# The state of the job might lag behind the end of its output: an ended
# entrypoint must not be mistaken for an interrupted one.
test_run_msb_job_state_lagging_behind() {
  use_fake_msb
  microvm_runtime msb
  FAKE_MSB_JOB_LAGS=2
  FAKE_MSB_EXEC_STATUS=3
  export FAKE_MSB_JOB_LAGS FAKE_MSB_EXEC_STATUS
  status=0
  microvm_run -n vm -e /ep -- img > /dev/null || status=$?
  assert_eq 3 "$status" "exit status of the entrypoint"
  assert_contains "$TEST_TMP/msb.log" "stop -f vm" "ended entrypoint, sandbox stopped"
}

test_msb_volume_drops_selinux_options() {
  assert_eq "/a:/b" "$(_msb_volume /a:/b)"
  assert_eq "/a:/b:ro" "$(_msb_volume /a:/b:ro)"
  assert_eq "/a:/b:rw" "$(_msb_volume /a:/b:Z,rw)"
  assert_eq "/a:/b:ro" "$(_msb_volume /a:/b:z,ro)"
  assert_eq "/a:/b" "$(_msb_volume /a:/b:Z)"
}

test_run_msb_translates_volumes() {
  use_fake_msb
  microvm_runtime msb
  microvm_run -n vm -e /ep -v /cache:/cache:Z,rw -- img
  assert_contains "$TEST_TMP/msb.log" "--volume /cache:/cache:rw "
  assert_not_contains "$TEST_TMP/msb.log" "Z"
}

test_run_msb_omits_zero_resources() {
  use_fake_msb
  microvm_runtime msb
  # shellcheck disable=SC2034 # Used in lib/microvm.sh
  KRUNVM_RUNNER_MSB_NET=all
  microvm_run -n vm -e /ep -- img
  log=$TEST_TMP/msb.log
  assert_contains "$log" "create --name vm --dns-nameserver 1.1.1.1 --net all img"
  assert_not_contains "$log" "--cpus"
  assert_not_contains "$log" "--memory"
}

test_msb_list_delete_pull() {
  use_fake_msb
  microvm_runtime msb
  printf 'GH-runner-1-a\nGH-runner-2-b\n' > "$TEST_TMP/msb.state"
  assert_eq "GH-runner-1-a GH-runner-2-b" "$(microvm_list | tr '\n' ' ' | sed 's/ $//')"

  microvm_delete GH-runner-1-a
  assert_contains "$TEST_TMP/msb.log" "remove -f GH-runner-1-a"
  assert_eq "GH-runner-2-b" "$(microvm_list)"

  microvm_pull some/image:tag other/image:tag
  assert_contains "$TEST_TMP/msb.log" "pull some/image:tag"
  assert_contains "$TEST_TMP/msb.log" "pull other/image:tag"
}

# msb stop does not wait for processes to clean up: the entrypoint gets TERM
# first, as with podman stop, and the sandbox is stopped once it has ended.
test_msb_stop_terms_entrypoint_first() {
  use_fake_msb
  microvm_runtime msb
  printf 'vm\n' > "$TEST_TMP/msb.state"
  printf 'vm\n' > "$TEST_TMP/msb.entrypoint"
  microvm_stop vm 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/msb.log" "inspect --format json vm" "machine-readable status"
  assert_contains "$TEST_TMP/msb.log" "exec --no-stdin vm -- sh -c kill -TERM"
  assert_eq "" "$(cat "$TEST_TMP/msb.entrypoint")" "entrypoint should have ended"
  assert_eq "stop -t 10 vm" "$(tail -n 1 "$TEST_TMP/msb.log")" "sandbox stopped last"
  assert_not_contains "$TEST_TMP/err" "did not end"
}

test_msb_stop_gives_up_on_entrypoint_after_timeout() {
  use_fake_msb
  microvm_runtime msb
  printf 'vm\n' > "$TEST_TMP/msb.state"
  printf 'vm\n' > "$TEST_TMP/msb.entrypoint"
  FAKE_MSB_ENTRYPOINT_IGNORES_TERM=1
  # shellcheck disable=SC2034 # Used in lib/microvm.sh
  KRUNVM_RUNNER_MSB_STOP_TIMEOUT=1
  export FAKE_MSB_ENTRYPOINT_IGNORES_TERM
  microvm_stop vm 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/err" "did not end within 1s"
  assert_eq "stop -t 1 vm" "$(tail -n 1 "$TEST_TMP/msb.log")" "sandbox stopped anyway"
}

# msb exec boots stopped sandboxes: nothing must be executed in them.
test_msb_stop_and_wait_exec_nothing_in_stopped_sandbox() {
  use_fake_msb
  microvm_runtime msb
  printf 'vm\n' > "$TEST_TMP/msb.state"
  printf 'vm\n' > "$TEST_TMP/msb.stopped"
  microvm_wait vm
  microvm_stop vm
  assert_not_contains "$TEST_TMP/msb.log" "exec "
}

# The sandbox idles once its entrypoint has ended: wait for the entrypoint,
# then stop the sandbox.
test_msb_wait_waits_for_entrypoint() {
  use_fake_msb
  microvm_runtime msb
  printf 'vm\n' > "$TEST_TMP/msb.state"
  printf 'vm\n' > "$TEST_TMP/msb.entrypoint"
  ( sleep 2; : > "$TEST_TMP/msb.entrypoint" ) &
  start=$(date +%s)
  microvm_wait vm
  [ $(( $(date +%s) - start )) -ge 1 ] || fail "microvm_wait returned before the entrypoint ended"
  assert_eq "stop -f vm" "$(tail -n 1 "$TEST_TMP/msb.log")" "idle sandbox stopped"
  assert_eq "vm" "$(cat "$TEST_TMP/msb.stopped")"
}

test_msb_stop_kills_after_timeout() {
  use_fake_msb
  microvm_runtime msb
  FAKE_MSB_STOP_HANGS=1
  export FAKE_MSB_STOP_HANGS
  microvm_stop vm 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/msb.log" "stop -t 10 vm"
  assert_contains "$TEST_TMP/msb.log" "stop -f vm"
}

test_runtime_os_defaults_to_uname() {
  # shellcheck disable=SC2016 # Expanded by the shell started
  _os=$(KRUNVM_RUNNER_OS='' sh -c '. "$1" && printf %s "$KRUNVM_RUNNER_OS"' sh "$REPO_ROOTDIR/lib/microvm.sh")
  assert_eq "$(uname -s)" "$_os"
}

# On macOS, only msb runs microVMs.
test_runtime_macos_rejects_podman_and_krunvm() {
  KRUNVM_RUNNER_OS=Darwin
  assert_fails microvm_runtime podman
  assert_contains "$TEST_TMP/out" "Runtime podman+krun is not supported on macOS, use msb"
  assert_fails microvm_runtime krunvm
  assert_contains "$TEST_TMP/out" "Runtime krunvm is not supported on macOS, use msb"
}

test_runtime_macos_accepts_msb() {
  use_fake_msb
  KRUNVM_RUNNER_OS=Darwin
  microvm_runtime msb
  assert_eq "msb" "$KRUNVM_RUNNER_RUNTIME"
  KRUNVM_RUNNER_RUNTIME=
  microvm_runtime ""
  assert_eq "msb" "$KRUNVM_RUNNER_RUNTIME"
}

# Without msb, macOS has no runtime, even when krun is installed.
test_runtime_macos_autodetects_msb_only() {
  mkdir -p "$TEST_TMP/bin"
  ln -s "$(command -v tr)" "$TEST_TMP/bin/tr"
  _path=$PATH
  PATH="$TESTS_ROOTDIR/fixtures/bin:$TEST_TMP/bin"
  # shellcheck disable=SC2034 # Used in lib/microvm.sh
  KRUNVM_RUNNER_OS=Darwin
  KRUNVM_RUNNER_RUNTIME=
  assert_fails microvm_runtime ""
  PATH=$_path
  assert_contains "$TEST_TMP/out" "Please install 'msb', the only runtime supported on macOS"
}

test_runtime_normalises_podman() {
  microvm_runtime "podman"
  assert_eq "podman+krun" "$KRUNVM_RUNNER_RUNTIME"
  microvm_runtime "podman+whatever"
  assert_eq "podman+krun" "$KRUNVM_RUNNER_RUNTIME"
}

test_runtime_rejects_unknown() {
  assert_fails microvm_runtime "bogus"
  assert_contains "$TEST_TMP/out" "Unknown microVM runtime: bogus"
}

test_run_builds_podman_command() {
  microvm_runtime podman
  microvm_run -n vm -c 2 -m 512 -d 9.9.9.9 -e /ep -v /a:/b -v /c:/d:ro -- img x y
  log=$TEST_TMP/podman.log
  assert_contains "$log" "run "
  assert_contains "$log" "--volume /a:/b:Z,rw"
  assert_contains "$log" "--volume /c:/d:ro"
  assert_contains "$log" "--runtime krun --rm --tty --name vm --cpus 2 --memory 512m --dns 9.9.9.9 --entrypoint /ep img x y"
  assert_eq 1 "$(count_lines "$TEST_TMP/podman.runs")"
}

test_run_requires_name() {
  microvm_runtime podman
  assert_fails microvm_run -- img
  assert_contains "$TEST_TMP/out" "No name specified"
}

test_run_requires_image() {
  microvm_runtime podman
  assert_fails microvm_run -n vm --
  assert_contains "$TEST_TMP/out" "No image specified"
}

test_list_delete_pull() {
  microvm_runtime podman
  printf 'GH-runner-1-a\nGH-runner-2-b\n' > "$TEST_TMP/podman.state"
  assert_eq "GH-runner-1-a GH-runner-2-b" "$(microvm_list | tr '\n' ' ' | sed 's/ $//')"

  microvm_delete GH-runner-1-a
  assert_contains "$TEST_TMP/podman.log" "rm -f GH-runner-1-a"
  assert_eq "GH-runner-2-b" "$(microvm_list)"

  microvm_pull some/image:tag
  assert_contains "$TEST_TMP/podman.log" "pull some/image:tag"
}

test_msb_pull_fails_on_first_error() {
  use_fake_msb
  microvm_runtime msb
  if microvm_pull bad/image good/image 2>/dev/null; then
    fail "pull should fail when one image cannot be pulled"
  fi
  assert_not_contains "$TEST_TMP/msb.log" "pull good/image"
}

test_msb_volume_resolves_relative_paths() {
  mkdir -p "$TEST_TMP/cache"
  assert_eq "$TEST_TMP/cache:/opt/cache" "$(_msb_volume cache:/opt/cache)"
  assert_eq "$TEST_TMP/cache:/opt/cache:ro" "$(_msb_volume ./cache:/opt/cache:Z,ro)"
  assert_eq "missing:/opt/x" "$(_msb_volume missing:/opt/x 2> "$TEST_TMP/err")"
  assert_contains "$TEST_TMP/err" "named volume"
}

# Prepend the fake curl to the PATH
use_fake_curl() {
  PATH="$TESTS_ROOTDIR/fixtures/curl:$PATH"
}

test_resolve_pinned_is_unchanged() {
  use_fake_curl
  assert_eq "o/i@sha256:abc" "$(microvm_resolve o/i@sha256:abc)"
  assert_eq 0 "$(count_lines "$TEST_TMP/curl.log")" "no registry request"
}

test_resolve_tag_to_digest() {
  use_fake_curl
  assert_eq "ghcr.io/o/i@sha256:feedface" "$(microvm_resolve ghcr.io/o/i:latest)"
  assert_contains "$TEST_TMP/curl.log" "https://ghcr.io/v2/o/i/manifests/latest"
  assert_contains "$TEST_TMP/curl.log" "application/vnd.oci.image.index.v1+json"
}

test_resolve_default_tag_and_port() {
  use_fake_curl
  assert_eq "localhost:5000/o/i@sha256:feedface" "$(microvm_resolve localhost:5000/o/i)"
  assert_contains "$TEST_TMP/curl.log" "https://localhost:5000/v2/o/i/manifests/latest"
}

test_resolve_docker_hub_names() {
  use_fake_curl
  assert_eq "alpine@sha256:feedface" "$(microvm_resolve alpine:3.22)"
  assert_contains "$TEST_TMP/curl.log" "https://registry-1.docker.io/v2/library/alpine/manifests/3.22"
  assert_eq "docker.io/library/alpine@sha256:feedface" "$(microvm_resolve docker.io/library/alpine)"
  assert_contains "$TEST_TMP/curl.log" "https://registry-1.docker.io/v2/library/alpine/manifests/latest"
  assert_eq "o/i@sha256:feedface" "$(microvm_resolve o/i:v1)"
  assert_contains "$TEST_TMP/curl.log" "https://registry-1.docker.io/v2/o/i/manifests/v1"
}

test_resolve_with_anonymous_token() {
  use_fake_curl
  FAKE_CURL_MODE=auth
  export FAKE_CURL_MODE
  assert_eq "ghcr.io/o/i@sha256:feedface" "$(microvm_resolve ghcr.io/o/i:latest)"
  assert_contains "$TEST_TMP/curl.log" "https://auth.example/token?service=registry.example&scope=repository:o/i:pull"
  assert_contains "$TEST_TMP/curl.log" "Authorization: Bearer faketoken"
  assert_eq 3 "$(grep -c -- '--connect-timeout 10 --max-time 30' "$TEST_TMP/curl.log")" \
    "all requests are bounded"
}

test_resolve_falls_back_on_errors() {
  use_fake_curl
  for FAKE_CURL_MODE in 404 fail hang; do
    export FAKE_CURL_MODE
    assert_eq "ghcr.io/o/i:latest" "$(microvm_resolve ghcr.io/o/i:latest 2> "$TEST_TMP/err")" \
      "unchanged reference on $FAKE_CURL_MODE"
    assert_contains "$TEST_TMP/err" "Cannot resolve digest"
  done
}

# Through a HTTPS proxy, curl outputs the answer to CONNECT first.
test_resolve_through_proxy() {
  use_fake_curl
  FAKE_CURL_PROXY=1
  FAKE_CURL_MODE=auth
  export FAKE_CURL_PROXY FAKE_CURL_MODE
  assert_eq "ghcr.io/o/i@sha256:feedface" "$(microvm_resolve ghcr.io/o/i:latest)"
  assert_contains "$TEST_TMP/curl.log" "Authorization: Bearer faketoken"
  FAKE_CURL_MODE=404
  assert_eq "ghcr.io/o/i:latest" "$(microvm_resolve ghcr.io/o/i:latest 2> "$TEST_TMP/err")"
  assert_contains "$TEST_TMP/err" "HTTP status: '404'"
}

# Seed the fake msb cache with images of ghcr.io/o/i pinned by digest (d1
# oldest to d4 newest), a tag of the same repository and another repository.
seed_msb_images() {
  cat > "$TEST_TMP/msb.images" <<EOI
2026-01-01T00:00:01.000+00:00 ghcr.io/o/i@sha256:d1
2026-01-01T00:00:02.000+00:00 ghcr.io/o/i@sha256:d2
2026-01-01T00:00:03.000+00:00 ghcr.io/o/i@sha256:d3
2026-01-01T00:00:04.000+00:00 ghcr.io/o/i@sha256:d4
2026-01-01T00:00:00.000+00:00 ghcr.io/o/i:main
2026-01-01T00:00:00.000+00:00 ghcr.io/o/other@sha256:x1
EOI
}

test_prune_keeps_latest() {
  use_fake_msb
  microvm_runtime msb
  seed_msb_images
  microvm_prune ghcr.io/o/i@sha256:d4 2
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d4"
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d3"
  assert_not_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d2"
  assert_not_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d1"
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/i:main" "tags are not pruned"
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/other@sha256:x1" "other repositories are not pruned"
}

test_prune_always_keeps_current() {
  use_fake_msb
  microvm_runtime msb
  seed_msb_images
  microvm_prune ghcr.io/o/i@sha256:d1 1
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d1"
  assert_eq 0 "$(grep -c 'o/i@sha256:d[234]' "$TEST_TMP/msb.images")" "all others removed"
}

test_prune_skips_images_in_use() {
  use_fake_msb
  microvm_runtime msb
  seed_msb_images
  echo "ghcr.io/o/i@sha256:d1" > "$TEST_TMP/msb.inuse"
  microvm_prune ghcr.io/o/i@sha256:d4 1
  assert_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d1" "image in use is kept"
  assert_not_contains "$TEST_TMP/msb.images" "ghcr.io/o/i@sha256:d2"
}

test_prune_disabled_or_not_applicable() {
  use_fake_msb
  microvm_runtime msb
  seed_msb_images
  microvm_prune ghcr.io/o/i@sha256:d4 0
  microvm_prune ghcr.io/o/i:latest 1
  assert_eq 6 "$(count_lines "$TEST_TMP/msb.images")" "nothing removed"
  microvm_runtime podman
  microvm_prune ghcr.io/o/i@sha256:d4 1
  assert_not_contains "$TEST_TMP/podman.log" "image"
}

# A partial list could hold old images only, and remove the ones to keep.
test_prune_nothing_when_listing_fails() {
  use_fake_msb
  microvm_runtime msb
  seed_msb_images
  FAKE_MSB_LIST_FAILS=1
  export FAKE_MSB_LIST_FAILS
  if microvm_prune ghcr.io/o/i@sha256:d4 1; then fail "failing to list should be reported"; fi
  assert_eq 6 "$(count_lines "$TEST_TMP/msb.images")" "nothing removed"
}

# Token endpoints may answer with token, access_token, or both.
test_resolve_token_fields() {
  use_fake_curl
  FAKE_CURL_MODE=auth
  export FAKE_CURL_MODE FAKE_CURL_TOKEN_FIELDS
  for FAKE_CURL_TOKEN_FIELDS in token access_token; do
    : > "$TEST_TMP/curl.log"
    assert_eq "ghcr.io/o/i@sha256:feedface" "$(microvm_resolve ghcr.io/o/i:latest)" \
      "resolved with $FAKE_CURL_TOKEN_FIELDS only"
    assert_contains "$TEST_TMP/curl.log" "Authorization: Bearer faketoken"
  done
}

# A failed query of the jobs leaves the state of the entrypoint unknown: never
# stop the sandbox then, the runner might still run, and need to unregister.
test_run_msb_job_query_failure_is_not_completion() {
  use_fake_msb
  microvm_runtime msb
  FAKE_MSB_JOBS_FAILS=100
  export FAKE_MSB_JOBS_FAILS
  status=0
  microvm_run -n vm -e /ep -- img > /dev/null || status=$?
  [ "$status" != 0 ] || fail "microvm_run should fail when the end cannot be confirmed"
  assert_not_contains "$TEST_TMP/msb.log" "stop " "sandbox must not be stopped"
}

# Transient failures are retried, and the exit status of the job kept.
test_run_msb_job_query_transient_failure() {
  use_fake_msb
  microvm_runtime msb
  FAKE_MSB_JOBS_FAILS=2
  FAKE_MSB_EXEC_STATUS=3
  export FAKE_MSB_JOBS_FAILS FAKE_MSB_EXEC_STATUS
  status=0
  microvm_run -n vm -e /ep -- img > /dev/null || status=$?
  assert_eq 3 "$status" "exit status of the entrypoint"
  assert_contains "$TEST_TMP/msb.log" "stop -f vm" "ended entrypoint, sandbox stopped"
}

# Waiting goes on while the state of the entrypoint is unknown.
test_msb_wait_through_job_query_failures() {
  use_fake_msb
  microvm_runtime msb
  printf 'vm\n' > "$TEST_TMP/msb.state"
  FAKE_MSB_JOBS_FAILS=2
  export FAKE_MSB_JOBS_FAILS
  microvm_wait vm
  assert_eq 3 "$(grep -c '^jobs ' "$TEST_TMP/msb.log")" "two failed queries, then not running"
  assert_eq "stop -f vm" "$(tail -n 1 "$TEST_TMP/msb.log")" "idle sandbox stopped"
}

# Stopping still asks the entrypoint to end when its state is unknown.
test_msb_stop_terms_entrypoint_in_unknown_state() {
  use_fake_msb
  microvm_runtime msb
  printf 'vm\n' > "$TEST_TMP/msb.state"
  printf 'vm\n' > "$TEST_TMP/msb.entrypoint"
  FAKE_MSB_JOBS_FAILS=1
  export FAKE_MSB_JOBS_FAILS
  microvm_stop vm 2> "$TEST_TMP/err"
  assert_contains "$TEST_TMP/msb.log" "exec --no-stdin vm -- sh -c kill -TERM"
  assert_eq "" "$(cat "$TEST_TMP/msb.entrypoint")" "entrypoint should have ended"
  assert_eq "stop -t 10 vm" "$(tail -n 1 "$TEST_TMP/msb.log")" "sandbox stopped last"
}

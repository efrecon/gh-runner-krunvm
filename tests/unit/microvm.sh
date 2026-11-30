#!/bin/sh

# Unit tests for lib/microvm.sh, against the fake podman in tests/fixtures/bin.
# Sourced by tests/run.sh.

# shellcheck source=lib/common.sh
. "$REPO_ROOTDIR/lib/common.sh"
# shellcheck source=lib/microvm.sh
. "$REPO_ROOTDIR/lib/microvm.sh"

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
  log=$TEST_TMP/msb.log
  assert_contains "$log" "run "
  assert_contains "$log" "--volume /a:/b "
  assert_contains "$log" "--volume /c:/d:ro "
  assert_contains "$log" "--cpus 2 --memory 512M --name vm --no-stdin --dns-nameserver 9.9.9.9 --net public --entrypoint /ep img -- -x y"
  assert_eq "vm" "$(cat "$TEST_TMP/msb.state")"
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
  assert_contains "$log" "run --name vm --no-stdin --dns-nameserver 1.1.1.1 --net all --entrypoint /ep img --"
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

  microvm_wait GH-runner-2-b
  assert_contains "$TEST_TMP/msb.log" "wait GH-runner-2-b"
  microvm_stop GH-runner-2-b
  assert_contains "$TEST_TMP/msb.log" "stop -t 10 GH-runner-2-b"
  assert_not_contains "$TEST_TMP/msb.log" "stop -f"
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

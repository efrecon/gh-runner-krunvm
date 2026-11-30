#!/bin/sh

# Unit tests for lib/microvm.sh, against the fake podman in tests/fixtures/bin.
# Sourced by tests/run.sh.

# shellcheck source=lib/common.sh
. "$REPO_ROOTDIR/lib/common.sh"
# shellcheck source=lib/microvm.sh
. "$REPO_ROOTDIR/lib/microvm.sh"

test_runtime_autodetects_podman_krun() {
  KRUNVM_RUNNER_RUNTIME=
  microvm_runtime ""
  assert_eq "podman+krun" "$KRUNVM_RUNNER_RUNTIME"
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

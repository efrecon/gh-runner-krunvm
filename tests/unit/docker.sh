#!/bin/sh

# Unit tests for docker/base/docker.sh, the docker CLI wrapper of the runner
# images, against the fake client in tests/fixtures/docker. Sourced by
# tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

# Print the command line that the wrapper passes to the real client.
docker() {
  PATH="$TESTS_ROOTDIR/fixtures/docker:$PATH" sh "$REPO_ROOTDIR/docker/base/docker.sh" "$@"
}

test_docker_run_uses_host_network() {
  assert_eq "run --network host -it alpine sh" "$(docker run -it alpine sh)"
  assert_eq "container run --network host alpine" "$(docker container run alpine)"
}

test_docker_other_commands_unchanged() {
  assert_eq "ps -a" "$(docker ps -a)"
  assert_eq "container ls" "$(docker container ls)"
  assert_eq "compose up -d" "$(docker compose up -d)"
}

test_docker_keeps_global_options() {
  out=$(docker --config /c -H unix:///s --tlsverify -D run alpine)
  assert_contains "$out" "--config /c"
  assert_contains "$out" "--host unix:///s"
  assert_contains "$out" "--tlsverify"
  assert_contains "$out" "--debug"
  assert_match "$out" ' run --network host alpine$'
  out=$(docker --config=/c --context=ctx ps)
  assert_contains "$out" "--config /c"
  assert_contains "$out" "--context ctx"
  assert_match "$out" ' ps$'
}

test_docker_without_command_shows_help() {
  assert_eq "help" "$(docker)"
}

test_docker_version() {
  assert_eq "--version" "$(docker --version)"
  assert_eq "--version" "$(docker -v)"
}

test_docker_container_without_subcommand() {
  assert_eq "container" "$(docker container)"
}

# Options unknown to the wrapper are passed, with what follows, after the
# global options parsed so far.
test_docker_unknown_global_option() {
  out=$(docker --config /c --unknown value ps)
  assert_contains "$out" "--config /c"
  assert_match "$out" ' --unknown value ps$'
}

test_docker_falls_back_to_docker() {
  mkdir -p "$TEST_TMP/bin"
  cp "$TESTS_ROOTDIR/fixtures/docker/docker.orig" "$TEST_TMP/bin/docker"
  assert_eq "ps" "$(PATH="$TEST_TMP/bin:$PATH" sh "$REPO_ROOTDIR/docker/base/docker.sh" ps)"
}

test_docker_fails_without_client() {
  # Only the tools that the wrapper needs, so no docker client is found.
  mkdir -p "$TEST_TMP/tools"
  for tool in tr readlink; do
    ln -s "$(command -v "$tool")" "$TEST_TMP/tools/$tool"
  done
  sh_bin=$(command -v sh)
  if PATH="$TEST_TMP/tools" "$sh_bin" "$REPO_ROOTDIR/docker/base/docker.sh" ps 2> "$TEST_TMP/err"; then
    fail "docker.sh should fail without a docker client"
  fi
  assert_contains "$TEST_TMP/err" "No docker binary found in PATH"
}

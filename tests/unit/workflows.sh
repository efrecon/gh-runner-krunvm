#!/bin/sh

# Unit tests for the helpers of the image workflows, in .github/workflows/helpers:
# version.sh against a fake github.com (tests/fixtures/github), and build.sh
# against a fake registry (tests/fixtures/registry). Sourced by tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

HELPERS=$REPO_ROOTDIR/.github/workflows/helpers

# Run version.sh, output in $TEST_TMP/out, logs in $TEST_TMP/err.
version() {
  PATH="$TESTS_ROOTDIR/fixtures/github:$PATH" GITHUB_OUTPUT="${GITHUB_OUTPUT:-}" \
    "$HELPERS/version.sh" "$@" > "$TEST_TMP/out" 2> "$TEST_TMP/err"
}

# Run build.sh, output in $TEST_TMP/out, logs in $TEST_TMP/err.
build() {
  PATH="$TESTS_ROOTDIR/fixtures/registry:$PATH" GITHUB_OUTPUT="${GITHUB_OUTPUT:-}" \
    GITHUB_REPOSITORY_OWNER="${GITHUB_REPOSITORY_OWNER:-}" \
    "$HELPERS/build.sh" "$@" > "$TEST_TMP/out" 2> "$TEST_TMP/err"
}

# Images that exist at the fake registry, for the version passed as an argument.
all_images() {
  for distro in ubuntu fedora; do
    printf 'ghcr.io/o/runner-krunvm-base-%s:%s\n' "$distro" "$1"
    printf 'ghcr.io/o/runner-krunvm-%s:%s\n' "$distro" "$1"
  done > "$TEST_TMP/registry.images"
}

test_version_latest_by_default() {
  version || { cat "$TEST_TMP/err" >&2; fail "version.sh failed"; }
  assert_eq "version=v2.400.0
latest=true" "$(cat "$TEST_TMP/out")"
  assert_contains "$TEST_TMP/curl.log" "https://github.com/actions/runner/releases/latest"
}

test_version_requested() {
  version 2.399.1 || { cat "$TEST_TMP/err" >&2; fail "version.sh failed"; }
  assert_eq "version=v2.399.1
latest=false" "$(cat "$TEST_TMP/out")"
  version v2.400.0 || fail "version.sh failed"
  assert_eq "version=v2.400.0
latest=true" "$(cat "$TEST_TMP/out")" "the latest, when requested"
}

test_version_rejects_invalid_versions() {
  for v in v2.338 2..338.2 v2.338.2.1 v2.338.x .2.338 2.338.2. latest; do
    if version "$v"; then fail "version.sh should reject '$v'"; fi
    assert_contains "$TEST_TMP/err" "Invalid version"
  done
}

test_version_rejects_missing_release() {
  if version v2.300.0; then fail "version.sh should reject a missing release"; fi
  assert_contains "$TEST_TMP/err" "No release v2.300.0"
}

test_version_fails_without_latest() {
  FAKE_GITHUB_LATEST=''
  export FAKE_GITHUB_LATEST
  if version; then fail "version.sh should fail when the latest cannot be resolved"; fi
  assert_contains "$TEST_TMP/err" "Could not resolve latest version"
}

test_version_fails_on_network_errors() {
  FAKE_GITHUB_FAIL=1
  export FAKE_GITHUB_FAIL
  if version; then fail "version.sh should fail on network errors"; fi
}

test_version_writes_step_outputs() {
  GITHUB_OUTPUT=$TEST_TMP/github_output version 2.399.1 || fail "version.sh failed"
  assert_eq "version=v2.399.1
latest=false" "$(cat "$TEST_TMP/github_output")"
}

test_build_not_needed_when_all_images_exist() {
  all_images v2.400.0
  build -n o v2.400.0 || { cat "$TEST_TMP/err" >&2; fail "build.sh failed"; }
  assert_eq "build=false" "$(cat "$TEST_TMP/out")"
  assert_eq 4 "$(count_lines "$TEST_TMP/docker.log")" "base and main images, for both distros"
}

test_build_needed_when_one_image_is_missing() {
  all_images v2.400.0
  grep -v 'runner-krunvm-fedora:' "$TEST_TMP/registry.images" > "$TEST_TMP/images"
  mv "$TEST_TMP/images" "$TEST_TMP/registry.images"
  build -n o v2.400.0 || fail "build.sh failed"
  assert_eq "build=true" "$(cat "$TEST_TMP/out")"
}

test_build_forced() {
  build -f || fail "build.sh failed"
  assert_eq "build=true" "$(cat "$TEST_TMP/out")"
  assert_no_file "$TEST_TMP/docker.log" "registry not queried when forced"
}

# Image references must be lowercase, GitHub logins need not be.
test_build_lowercases_namespace() {
  all_images v2.400.0
  GITHUB_REPOSITORY_OWNER=O build v2.400.0 || fail "build.sh failed"
  assert_eq "build=false" "$(cat "$TEST_TMP/out")"
  assert_contains "$TEST_TMP/docker.log" "ghcr.io/o/runner-krunvm-base-ubuntu:v2.400.0"
}

# GHCR answers denied for packages that do not exist (yet), e.g. in forks.
test_build_access_denied_is_missing() {
  FAKE_REGISTRY_ERROR=denied
  export FAKE_REGISTRY_ERROR
  build -n o v2.400.0 || fail "build.sh failed"
  assert_eq "build=true" "$(cat "$TEST_TMP/out")"
  assert_contains "$TEST_TMP/err" "Access denied"
}

# Other errors must not trigger a rebuild, which would move the latest tag.
test_build_fails_on_other_registry_errors() {
  FAKE_REGISTRY_ERROR=network
  export FAKE_REGISTRY_ERROR
  if build -n o v2.400.0; then fail "build.sh should fail on registry errors"; fi
  assert_contains "$TEST_TMP/err" "Cannot check if"
  assert_eq "" "$(cat "$TEST_TMP/out")" "no build decision"
}

# podman emulating the docker CLI has buildx, but no imagetools.
test_build_falls_back_to_manifest_inspect() {
  all_images v2.400.0
  FAKE_DOCKER_NO_IMAGETOOLS=1
  export FAKE_DOCKER_NO_IMAGETOOLS
  build -n o v2.400.0 || { cat "$TEST_TMP/err" >&2; fail "build.sh failed"; }
  assert_eq "build=false" "$(cat "$TEST_TMP/out")"
  assert_contains "$TEST_TMP/docker.log" "manifest inspect ghcr.io/o/runner-krunvm-fedora:v2.400.0"
}

test_build_requires_version_and_namespace() {
  if build -n o; then fail "build.sh should require a version"; fi
  assert_contains "$TEST_TMP/err" "No version specified"
  if build v2.400.0; then fail "build.sh should require a namespace"; fi
  assert_contains "$TEST_TMP/err" "No namespace specified"
}

test_build_writes_step_outputs() {
  GITHUB_OUTPUT=$TEST_TMP/github_output build -f || fail "build.sh failed"
  assert_eq "build=true" "$(cat "$TEST_TMP/github_output")"
}

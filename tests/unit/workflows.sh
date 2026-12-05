#!/bin/sh

# Unit tests for the helpers of the workflows, in .github/workflows/helpers:
# version.sh against a fake github.com (tests/fixtures/github), build.sh
# against a fake registry (tests/fixtures/registry), release.sh and tap.sh.
# Also checks the lib modules that the images copy and the workflows watch.
# Sourced by tests/run.sh.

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

# Run release.sh, archive and checksums in $TEST_TMP/dist, output in
# $TEST_TMP/out, logs in $TEST_TMP/err.
release() {
  mkdir -p "$TEST_TMP/dist"
  GITHUB_OUTPUT="${GITHUB_OUTPUT:-}" \
    "$HELPERS/release.sh" -d "$TEST_TMP/dist" "$@" > "$TEST_TMP/out" 2> "$TEST_TMP/err"
}

# Check the checksums in $TEST_TMP/dist, as users would.
check_sums() {
  if command -v sha256sum >/dev/null 2>&1; then
    ( cd "$TEST_TMP/dist" && sha256sum -c SHA256SUMS )
  else
    ( cd "$TEST_TMP/dist" && shasum -a 256 -c SHA256SUMS )
  fi
}

test_release_archive_content() {
  release v1.2.0 || { cat "$TEST_TMP/err" >&2; fail "release.sh failed"; }
  assert_file "$TEST_TMP/dist/gh-runner-krunvm-v1.2.0.tar.gz"
  assert_eq "gh-runner-krunvm-v1.2.0/LICENSE
gh-runner-krunvm-v1.2.0/README.md
gh-runner-krunvm-v1.2.0/lib/common.sh
gh-runner-krunvm-v1.2.0/lib/env.sh
gh-runner-krunvm-v1.2.0/lib/microvm.sh
gh-runner-krunvm-v1.2.0/orchestrator.sh
gh-runner-krunvm-v1.2.0/runner.sh" \
    "$(tar -tzf "$TEST_TMP/dist/gh-runner-krunvm-v1.2.0.tar.gz" | grep -v '/$' | LC_ALL=C sort)"
}

test_release_scripts_report_version() {
  release v1.2.0-rc.1 || { cat "$TEST_TMP/err" >&2; fail "release.sh failed"; }
  tar -xzf "$TEST_TMP/dist/gh-runner-krunvm-v1.2.0-rc.1.tar.gz" -C "$TEST_TMP"
  dir=$TEST_TMP/gh-runner-krunvm-v1.2.0-rc.1
  [ -x "$dir/orchestrator.sh" ] || fail "orchestrator.sh is not executable"
  [ -x "$dir/runner.sh" ] || fail "runner.sh is not executable"
  assert_eq "v1.2.0-rc.1" "$("$dir/orchestrator.sh" -V)"
  assert_eq "v1.2.0-rc.1" "$("$dir/runner.sh" -V)"
}

test_release_checksums() {
  release v1.2.0 || { cat "$TEST_TMP/err" >&2; fail "release.sh failed"; }
  assert_match "$(cat "$TEST_TMP/dist/SHA256SUMS")" '^[0-9a-f]{64}  gh-runner-krunvm-v1\.2\.0\.tar\.gz$'
  check_sums >/dev/null 2>&1 || fail "checksums do not match"
  printf x >> "$TEST_TMP/dist/gh-runner-krunvm-v1.2.0.tar.gz"
  if check_sums >/dev/null 2>&1; then fail "checksums should not match an altered archive"; fi
}

test_release_rejects_invalid_versions() {
  for v in 1.2.0 v1.2 v1.2.0.3 latest "v1.2.0;rm"; do
    if release "$v"; then fail "release.sh should reject '$v'"; fi
    assert_contains "$TEST_TMP/err" "Invalid version"
  done
  if release; then fail "release.sh should require a version"; fi
  assert_contains "$TEST_TMP/err" "No version specified"
}

test_release_writes_step_outputs() {
  GITHUB_OUTPUT=$TEST_TMP/github_output release v1.2.0 || fail "release.sh failed"
  dist=$(cd -P "$TEST_TMP/dist" && pwd -P)
  assert_eq "archive=$dist/gh-runner-krunvm-v1.2.0.tar.gz
checksums=$dist/SHA256SUMS" "$(cat "$TEST_TMP/github_output")"
}

# Sorted names of the lib modules that the files $2... list, one per line,
# extracted with the sed expression $1.
modules() {
  _m_expr=$1
  shift
  sed -n "$_m_expr" "$@" | tr ' ' '\n' | sed -e 's,^lib/,,' -e 's,\.sh$,,' | grep -v '^$' | LC_ALL=C sort -u
  unset _m_expr
}

# The runner dockerfiles copy, and the workflows watch, exactly the lib modules
# that the scripts of their images load: a missing module breaks the images.
test_images_copy_and_watch_their_modules() {
  want=$(modules 's/^for module in \(.*\); do$/\1/p' "$REPO_ROOTDIR"/docker/base/*.sh "$REPO_ROOTDIR"/docker/runner/*.sh)
  [ -n "$want" ] || fail "no modules loaded under docker/"
  for f in runner.dockerfile base.ubuntu.dockerfile base.fedora.dockerfile; do
    assert_eq "$want" \
      "$(modules 's,^COPY \(lib/.*\) [^ ]*/lib/$,\1,p' "$REPO_ROOTDIR/docker/$f")" \
      "lib modules copied by docker/$f"
  done
  for f in images.yml dev.yml; do
    assert_eq "$want" \
      "$(modules 's,^ *- \(lib/.*\)$,\1,p' "$REPO_ROOTDIR/.github/workflows/$f")" \
      "lib modules watched by .github/workflows/$f"
  done
}

# Run tap.sh on the TAP in $TEST_TMP/tap, output in $TEST_TMP/out, logs in
# $TEST_TMP/err, summary in $TEST_TMP/summary.
tap() {
  TAP_SUMMARY="$TEST_TMP/summary" "$HELPERS/tap.sh" "$@" \
    < "$TEST_TMP/tap" > "$TEST_TMP/out" 2> "$TEST_TMP/err"
}

test_tap_copies_and_summarises_success() {
  printf 'ok 1 - unit/a.sh:test_a\nok 2 - unit/a.sh:test_b # SKIP\n1..2\n# all 1 test(s) passed, 1 skipped\n' \
    > "$TEST_TMP/tap"
  tap -t "50%s tests" -v || { cat "$TEST_TMP/err" >&2; fail "tap.sh failed"; }
  assert_eq "$(cat "$TEST_TMP/tap")" "$(cat "$TEST_TMP/out")" "TAP copied as is"
  assert_eq "### ✅ 50%s tests: 1 test(s) passed, 1 skipped" "$(sed -n 1p "$TEST_TMP/summary")"
  assert_contains "$TEST_TMP/err" "✅ 50%s tests: 1 test(s) passed" "% kept in logs"
}

test_tap_annotates_failures() {
  printf 'ok 1 - unit/workflows.sh:test_a\nnot ok 2 - unit/workflows.sh:test_tap_annotates_failures\n#   50%% done: a, b\n#   FAIL: boom\n1..2\n' \
    > "$TEST_TMP/tap"
  if TAP_WORKSPACE=$REPO_ROOTDIR tap -a true -d "$TESTS_ROOTDIR" -t "tests (ash)"; then
    fail "tap.sh should fail on failed tests"
  fi
  line=$(grep -n '^test_tap_annotates_failures()' "$TESTS_ROOTDIR/unit/workflows.sh" | cut -d: -f1)
  assert_eq "::error file=tests/unit/workflows.sh,title=tests (ash)%3A test_tap_annotates_failures,line=$line::50%25 done: a, b%0AFAIL: boom" \
    "$(grep '^::' "$TEST_TMP/out")"
  assert_eq "### ❌ tests (ash): 1 of 2 test(s) failed" "$(sed -n 1p "$TEST_TMP/summary")"
  assert_contains "$TEST_TMP/summary" "<details><summary><code>unit/workflows.sh:test_tap_annotates_failures</code></summary>"
  assert_contains "$TEST_TMP/summary" "50% done: a, b"
}

test_tap_annotation_options() {
  printf 'not ok 1 - unit/missing.sh:test_a\n#   one\n#   two\n1..1\n' > "$TEST_TMP/tap"
  if tap -a true -n 1; then fail "tap.sh should fail on failed tests"; fi
  assert_eq "::error title=Tests%3A test_a::... 1 line(s) left out%0Atwo" "$(grep '^::' "$TEST_TMP/out")" \
    "no file when missing, last line"
  if tap; then fail "tap.sh should fail on failed tests"; fi
  assert_not_contains "$TEST_TMP/out" "::error" "no annotation outside GitHub"
  if GITHUB_ACTIONS=true tap; then fail "tap.sh should fail on failed tests"; fi
  assert_contains "$TEST_TMP/out" "::error" "annotations in GitHub"
}

test_tap_encodes_carriage_returns() {
  printf 'not ok 1 - unit/a.sh:test_a\n#   progress\rfailed\r\n1..1\n' > "$TEST_TMP/tap"
  if tap -a true; then fail "tap.sh should fail on failed tests"; fi
  assert_eq "::error title=Tests%3A test_a::progress%0Dfailed" "$(grep '^::' "$TEST_TMP/out")"
}

# A name that is not a function, here an invalid regex, gets no line.
test_tap_annotates_odd_test_names() {
  printf 'not ok 1 - unit/workflows.sh:test_x(\nok 2 - unit/workflows.sh:test_b\n1..2\n' > "$TEST_TMP/tap"
  if TAP_WORKSPACE=$REPO_ROOTDIR tap -a true -d "$TESTS_ROOTDIR"; then fail "tap.sh should fail on failed tests"; fi
  assert_eq "::error file=tests/unit/workflows.sh,title=Tests%3A test_x(::Test failed" "$(grep '^::' "$TEST_TMP/out")"
  assert_contains "$TEST_TMP/out" "ok 2 - unit/workflows.sh:test_b" "the TAP output is copied whole"
}

test_tap_annotates_only_workspace_files() {
  printf 'not ok 1 - unit/workflows.sh:test_a\n1..1\n' > "$TEST_TMP/tap"
  if tap -a true -d "$TESTS_ROOTDIR"; then fail "tap.sh should fail on failed tests"; fi
  assert_eq "::error title=Tests%3A test_a::Test failed" "$(grep '^::' "$TEST_TMP/out")" "outside the workspace"
}

test_tap_limits_annotations() {
  for i in 1 2 3 4; do printf 'not ok %d - unit/a.sh:test_%d\n' "$i" "$i"; done > "$TEST_TMP/tap"
  printf '1..4\n' >> "$TEST_TMP/tap"
  if tap -a true -m 3; then fail "tap.sh should fail on failed tests"; fi
  assert_eq "::error title=Tests%3A test_1::Test failed
::error title=Tests%3A test_2::Test failed
::error title=Tests::2 more failed test(s), see the summary of the job" "$(grep '^::' "$TEST_TMP/out")"
  if tap -a true -m 4; then fail "tap.sh should fail on failed tests"; fi
  assert_eq 4 "$(grep -c '^::' "$TEST_TMP/out")" "all, when they fit"
}

test_tap_escapes_and_limits_summary() {
  {
    printf 'not ok 1 - unit/a.sh:test_<a>\n'
    i=1
    while [ "$i" -le 250 ]; do printf '#   line %d\n' "$i"; i=$((i + 1)); done
    printf '#   ```\n#   <b>&</b>\n1..1\n'
  } > "$TEST_TMP/tap"
  if tap; then fail "tap.sh should fail on failed tests"; fi
  assert_contains "$TEST_TMP/summary" "<code>unit/a.sh:test_&lt;a&gt;</code>"
  assert_contains "$TEST_TMP/summary" "&lt;b&gt;&amp;&lt;/b&gt;"
  assert_contains "$TEST_TMP/summary" "... 52 line(s) left out"
  if grep -qx 'line 52' "$TEST_TMP/summary"; then fail "line 52 should be left out"; fi
  grep -qx 'line 53' "$TEST_TMP/summary" || fail "line 53 should be kept"
}

test_tap_limits_summary_size() {
  {
    for i in 1 2 3; do
      printf 'not ok %d - unit/a.sh:test_%d\n' "$i" "$i"
      j=1
      while [ "$j" -le 20 ]; do printf '#   output line %d of test %d\n' "$j" "$i"; j=$((j + 1)); done
    done
    printf '1..3\n'
  } > "$TEST_TMP/tap"
  printf 'earlier content\n' > "$TEST_TMP/summary"
  if tap -b 2000; then fail "tap.sh should fail on failed tests"; fi
  assert_eq 1 "$(grep -c '<details>' "$TEST_TMP/summary")" "only the failures that fit"
  assert_contains "$TEST_TMP/summary" "2 failed test(s) left out to keep the summary small"
  [ "$(wc -c < "$TEST_TMP/summary")" -le 2000 ] || fail "summary larger than the budget"
}

test_tap_fails_when_tests_do_not_finish() {
  printf 'ok 1 - unit/a.sh:test_a\n' > "$TEST_TMP/tap"
  if tap -a true; then fail "tap.sh should fail without a plan"; fi
  assert_eq "### ❌ Tests: did not finish, 1 test(s) ran, 0 failed" "$(sed -n 1p "$TEST_TMP/summary")"
  assert_contains "$TEST_TMP/out" "::error title=Tests::Tests did not finish"
  printf 'ok 1 - unit/a.sh:test_a\n1..2\n' > "$TEST_TMP/tap"
  if tap; then fail "tap.sh should fail when tests are missing"; fi
  : > "$TEST_TMP/tap"
  if tap; then fail "tap.sh should fail without input"; fi
}

test_tap_fails_without_tests() {
  printf '1..0\n' > "$TEST_TMP/tap"
  if tap; then fail "tap.sh should fail without tests"; fi
  assert_eq "### ❌ Tests: no tests ran" "$(sed -n 1p "$TEST_TMP/summary")"
  printf 'ok 1 - unit/a.sh:test_a # SKIP\n1..1\n' > "$TEST_TMP/tap"
  if tap; then fail "tap.sh should fail when all tests are skipped"; fi
}

test_tap_rejects_invalid_counts() {
  : > "$TEST_TMP/tap"
  for opt in -n -m -b; do
    for n in 0 -1 x; do
      if tap "$opt" "$n"; then fail "tap.sh should reject $opt $n"; fi
      assert_contains "$TEST_TMP/err" "positive integers"
    done
  done
  if TAP_DETAILS=0 tap; then fail "tap.sh should reject TAP_DETAILS=0"; fi
}

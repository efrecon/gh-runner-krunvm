#!/bin/sh

# Unit tests for install/install.sh, against the fake github.com in
# tests/fixtures/github and the fake sudo in tests/fixtures/sudo. Sourced by
# tests/run.sh.

# Shell sanity. Stop on errors and undefined variables.
set -eu
# shellcheck disable=SC3040 # now part of POSIX, but not everywhere yet!
if set -o | grep -q 'pipefail'; then set -o pipefail; fi

INSTALLER=$REPO_ROOTDIR/install/install.sh

# Publish release $1 at the fake github.com, as release.sh would. Its
# orchestrator.sh prints $2, the release by default, when called with -V.
publish() {
  stage=$TEST_TMP/stage/gh-runner-krunvm-$1
  mkdir -p "$stage" "$TEST_TMP/downloads/$1"
  printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "${2:-$1}" > "$stage/orchestrator.sh"
  chmod a+x "$stage/orchestrator.sh"
  tar -czf "$TEST_TMP/downloads/$1/gh-runner-krunvm-$1.tar.gz" -C "$TEST_TMP/stage" "gh-runner-krunvm-$1"
  if command -v sha256sum >/dev/null 2>&1; then
    ( cd "$TEST_TMP/downloads/$1" && sha256sum "gh-runner-krunvm-$1.tar.gz" > SHA256SUMS )
  else
    ( cd "$TEST_TMP/downloads/$1" && shasum -a 256 "gh-runner-krunvm-$1.tar.gz" > SHA256SUMS )
  fi
}

# Run install.sh against the fake github.com, where v1.2.0 is the latest
# release. Output in $TEST_TMP/out, logs in $TEST_TMP/err, at the info level
# unless INSTALL_VERBOSE is set.
run_install() {
  PATH="$TESTS_ROOTDIR/fixtures/github:$PATH" \
    FAKE_GITHUB_LATEST=${FAKE_GITHUB_LATEST-v1.2.0} \
    FAKE_GITHUB_DOWNLOADS=$TEST_TMP/downloads \
    INSTALL_VERBOSE=${INSTALL_VERBOSE:-2} \
      sh "$INSTALLER" "$@" > "$TEST_TMP/out" 2> "$TEST_TMP/err"
}

# Run install.sh with the fake sudo first in the PATH.
run_install_sudo() {
  PATH="$TESTS_ROOTDIR/fixtures/sudo:$PATH" run_install "$@"
}

# Permissions do not apply to root: pass the tests that need them.
skip_as_root() {
  if [ "$(id -u)" = 0 ]; then
    printf 'Running as root, skipping\n' >&2
    exit 0
  fi
}

test_install_requires_target() {
  if run_install; then fail "install.sh should require a target"; fi
  assert_contains "$TEST_TMP/err" "No target directory given"
}

test_install_help_when_piped() {
  sh -s -- -h < "$INSTALLER" > "$TEST_TMP/out"
  assert_contains "$TEST_TMP/out" "-r VERSION"
  assert_contains "$TEST_TMP/out" "TARGET"
  assert_contains "$TEST_TMP/out" "INSTALL_PROJECT=efrecon/gh-runner-krunvm"
}

test_install_rejects_long_options() {
  publish v1.2.0
  mkdir "$TEST_TMP/--dry-run"
  if ( cd "$TEST_TMP" && run_install --dry-run ); then fail "install.sh should reject --dry-run"; fi
  assert_contains "$TEST_TMP/out" "Usage:"
  assert_no_file "$TEST_TMP/--dry-run/orchestrator.sh"
}

test_install_double_dash_ends_options() {
  publish v1.2.0
  run_install -- "$TEST_TMP/target" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_file "$TEST_TMP/target/orchestrator.sh"
}

test_install_link_into_xdg_directories() {
  skip_as_root
  publish v1.2.0
  PATH="$TEST_TMP/bin:$PATH" XDG_DATA_HOME=$TEST_TMP/data XDG_BIN_HOME=$TEST_TMP/bin run_install -i ||
    { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_eq "v1.2.0" "$(cat "$TEST_TMP/out")"
  assert_file "$TEST_TMP/data/gh-runner-krunvm/orchestrator.sh"
  assert_eq "$TEST_TMP/data/gh-runner-krunvm/orchestrator.sh" "$(readlink "$TEST_TMP/bin/krun-orchestrator")"
  assert_eq "$TEST_TMP/data/gh-runner-krunvm/runner.sh" "$(readlink "$TEST_TMP/bin/krun-runner")"
  assert_not_contains "$TEST_TMP/err" "WRN"
}

test_install_link_with_prefix() {
  skip_as_root
  publish v1.2.0
  PATH="$TEST_TMP/bin:$PATH" INSTALL_CMD_PREFIX=gh XDG_DATA_HOME=$TEST_TMP/data XDG_BIN_HOME=$TEST_TMP/bin \
    run_install -i || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_eq "v1.2.0" "$(cat "$TEST_TMP/out")"
  assert_file "$TEST_TMP/bin/gh-orchestrator"
  assert_eq "$TEST_TMP/data/gh-runner-krunvm/runner.sh" "$(readlink "$TEST_TMP/bin/gh-runner")"
  assert_no_file "$TEST_TMP/bin/krun-orchestrator"
}

test_install_link_shadowed_in_path() {
  skip_as_root
  publish v1.2.0
  mkdir -p "$TEST_TMP/other"
  printf '#!/bin/sh\nprintf "v0.0.1\\n"\n' > "$TEST_TMP/other/krun-orchestrator"
  chmod a+x "$TEST_TMP/other/krun-orchestrator"
  PATH="$TEST_TMP/other:$TEST_TMP/bin:$PATH" XDG_DATA_HOME=$TEST_TMP/data XDG_BIN_HOME=$TEST_TMP/bin \
    run_install -i || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_contains "$TEST_TMP/err" "krun-orchestrator in the PATH is $TEST_TMP/other/krun-orchestrator"
  assert_eq "v1.2.0" "$(cat "$TEST_TMP/out")"
  assert_not_contains "$TEST_TMP/err" "report version"
}

test_install_link_relative_target() {
  skip_as_root
  publish v1.2.0
  if ! ( cd "$TEST_TMP" && XDG_BIN_HOME=$TEST_TMP/bin run_install -i target ); then
    cat "$TEST_TMP/err" >&2
    fail "install.sh failed"
  fi
  assert_eq "$TEST_TMP/target/orchestrator.sh" "$(readlink "$TEST_TMP/bin/krun-orchestrator")"
  assert_eq "v1.2.0" "$(cat "$TEST_TMP/out")"
  assert_contains "$TEST_TMP/err" "Cannot run krun-orchestrator from the PATH, add $TEST_TMP/bin to it"
}

test_install_link_dry_run() {
  skip_as_root
  publish v1.2.0
  XDG_DATA_HOME=$TEST_TMP/data XDG_BIN_HOME=$TEST_TMP/bin run_install -i -n ||
    { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_contains "$TEST_TMP/err" "would run: ln -sf $TEST_TMP/data/gh-runner-krunvm/runner.sh $TEST_TMP/bin/krun-runner"
  assert_no_file "$TEST_TMP/data"
  assert_no_file "$TEST_TMP/bin"
}

test_install_latest_into_existing_directory() {
  publish v1.2.0
  mkdir "$TEST_TMP/target"
  run_install "$TEST_TMP/target" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_eq "v1.2.0" "$(cat "$TEST_TMP/out")"
  assert_file "$TEST_TMP/target/orchestrator.sh"
  assert_contains "$TEST_TMP/curl.log" "https://github.com/efrecon/gh-runner-krunvm/releases/latest"
  assert_not_contains "$TEST_TMP/err" "Created directory"
}

test_install_creates_missing_target() {
  publish v1.2.0
  run_install "$TEST_TMP/a/b" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_file "$TEST_TMP/a/b/orchestrator.sh"
  assert_contains "$TEST_TMP/err" "Created directory $TEST_TMP/a/b"
}

test_install_creates_relative_target() {
  publish v1.2.0
  run_install target || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_file "$TEST_TMP/target/orchestrator.sh"
}

test_install_target_with_leading_dash() {
  publish v1.2.0
  run_install -- -target || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_file "$TEST_TMP/-target/orchestrator.sh"
}

test_install_rejects_file_target() {
  publish v1.2.0
  : > "$TEST_TMP/file"
  if run_install "$TEST_TMP/file"; then fail "install.sh should reject a file"; fi
  assert_contains "$TEST_TMP/err" "is not a directory"
}

test_install_given_version() {
  publish v1.1.0
  run_install -r v1.1.0 "$TEST_TMP/t1" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_eq "v1.1.0" "$(cat "$TEST_TMP/out")"
  run_install -r 1.1.0 "$TEST_TMP/t2" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_eq "v1.1.0" "$(cat "$TEST_TMP/out")"
  INSTALL_VERSION=v1.1.0 run_install "$TEST_TMP/t3" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_eq "v1.1.0" "$(cat "$TEST_TMP/out")"
  assert_not_contains "$TEST_TMP/curl.log" "releases/latest"
}

test_install_warns_on_version_mismatch() {
  publish v1.2.0 dev
  run_install "$TEST_TMP/target" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_eq "dev" "$(cat "$TEST_TMP/out")"
  assert_contains "$TEST_TMP/err" "report version dev, expected v1.2.0"
}

test_install_checksum_mismatch() {
  publish v1.2.0
  printf x >> "$TEST_TMP/downloads/v1.2.0/gh-runner-krunvm-v1.2.0.tar.gz"
  if run_install "$TEST_TMP/target"; then fail "install.sh should detect the mismatch"; fi
  assert_contains "$TEST_TMP/err" "Checksum mismatch"
  assert_no_file "$TEST_TMP/target"
}

test_install_checksum_other_files() {
  publish v1.2.0
  printf '%064d  gh-runner-krunvm-v1.2.0.tar.gz.sig\n' 0 >> "$TEST_TMP/downloads/v1.2.0/SHA256SUMS"
  run_install "$TEST_TMP/target" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_eq "v1.2.0" "$(cat "$TEST_TMP/out")"
}

test_install_checksum_missing() {
  publish v1.2.0
  printf '%064d  other.tar.gz\n' 0 > "$TEST_TMP/downloads/v1.2.0/SHA256SUMS"
  if run_install "$TEST_TMP/target"; then fail "install.sh should fail without a checksum"; fi
  assert_contains "$TEST_TMP/err" "No checksum for gh-runner-krunvm-v1.2.0.tar.gz"
  assert_no_file "$TEST_TMP/target"
}

test_install_no_release() {
  if FAKE_GITHUB_LATEST="" run_install "$TEST_TMP/target"; then fail "install.sh should fail without releases"; fi
  assert_contains "$TEST_TMP/err" "No release found"
  assert_no_file "$TEST_TMP/target"
}

test_install_missing_release() {
  if run_install -r v9.9.9 "$TEST_TMP/target"; then fail "install.sh should fail on a missing release"; fi
  assert_contains "$TEST_TMP/err" "Cannot download release v9.9.9"
}

test_install_retries() {
  publish v1.2.0
  run_install "$TEST_TMP/t1" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_eq 3 "$(grep -c -- '--retry 3 ' "$TEST_TMP/curl.log")" "all downloads retry 3 times by default"
  INSTALL_RETRIES=0 run_install "$TEST_TMP/t2" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_contains "$TEST_TMP/curl.log" "--retry 0 "
  for n in -1 x; do
    if INSTALL_RETRIES=$n run_install "$TEST_TMP/t3"; then fail "install.sh should reject $n retries"; fi
    assert_contains "$TEST_TMP/err" "Invalid number of retries"
  done
}

test_install_dry_run_missing_target() {
  publish v1.2.0
  run_install -n "$TEST_TMP/a/b" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_eq "v1.2.0" "$(cat "$TEST_TMP/out")"
  assert_contains "$TEST_TMP/err" "would run: mkdir -p $TEST_TMP/a/b"
  assert_contains "$TEST_TMP/err" "would run: tar -xzf"
  assert_not_contains "$TEST_TMP/err" "Created directory"
  assert_no_file "$TEST_TMP/a"
}

test_install_dry_run_existing_target() {
  publish v1.2.0
  mkdir "$TEST_TMP/target"
  INSTALL_DRYRUN=1 run_install "$TEST_TMP/target" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_contains "$TEST_TMP/err" "would run: tar -xzf"
  assert_no_file "$TEST_TMP/target/orchestrator.sh"
}

test_install_quiet_by_default() {
  publish v1.2.0
  INSTALL_VERBOSE=0 run_install "$TEST_TMP/a/b" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_eq "v1.2.0" "$(cat "$TEST_TMP/out")"
  assert_eq "" "$(cat "$TEST_TMP/err")" "nothing logged by default"
}

test_install_dry_run_logs_at_info() {
  publish v1.2.0
  INSTALL_VERBOSE=0 run_install -n "$TEST_TMP/target" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_contains "$TEST_TMP/err" "would run: mkdir -p $TEST_TMP/target"
  INSTALL_VERBOSE=3 run_install -n "$TEST_TMP/target" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_contains "$TEST_TMP/err" "[DBG]" "a higher level is kept"
}

test_install_dry_run_still_verifies() {
  publish v1.2.0
  printf x >> "$TEST_TMP/downloads/v1.2.0/gh-runner-krunvm-v1.2.0.tar.gz"
  if run_install -n "$TEST_TMP/target"; then fail "install.sh should detect the mismatch"; fi
  assert_contains "$TEST_TMP/err" "Checksum mismatch"
}

test_install_dry_run_shows_sudo() {
  skip_as_root
  publish v1.2.0
  mkdir "$TEST_TMP/parent"
  chmod 555 "$TEST_TMP/parent"
  run_install_sudo -n "$TEST_TMP/parent/target" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  chmod 755 "$TEST_TMP/parent"
  assert_contains "$TEST_TMP/err" "would run: sudo mkdir -p $TEST_TMP/parent/target"
  assert_contains "$TEST_TMP/err" "would run: sudo tar -xzf"
  assert_no_file "$TEST_TMP/sudo.log"
  assert_no_file "$TEST_TMP/parent/target"
}

test_install_rejects_invalid_versions() {
  for v in v1.2 1.2.0.3 latest "v1.2.0;rm"; do
    if run_install -r "$v" "$TEST_TMP/target"; then fail "install.sh should reject '$v'"; fi
    assert_contains "$TEST_TMP/err" "Invalid version"
  done
}

test_install_sudo_for_readonly_target() {
  skip_as_root
  publish v1.2.0
  mkdir "$TEST_TMP/target"
  chmod 555 "$TEST_TMP/target"
  FAKE_SUDO_UNLOCK=$TEST_TMP/target run_install_sudo "$TEST_TMP/target" ||
    { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_contains "$TEST_TMP/sudo.log" "tar -xzf"
  assert_contains "$TEST_TMP/err" "Using sudo to write to $TEST_TMP/target"
  assert_file "$TEST_TMP/target/orchestrator.sh"
}

test_install_sudo_for_readonly_parent() {
  skip_as_root
  publish v1.2.0
  mkdir "$TEST_TMP/parent"
  chmod 555 "$TEST_TMP/parent"
  FAKE_SUDO_UNLOCK=$TEST_TMP/parent run_install_sudo "$TEST_TMP/parent/a/b" ||
    { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_contains "$TEST_TMP/sudo.log" "mkdir -p $TEST_TMP/parent/a/b"
  assert_contains "$TEST_TMP/err" "Created directory $TEST_TMP/parent/a/b"
  assert_file "$TEST_TMP/parent/a/b/orchestrator.sh"
}

test_install_no_sudo_for_writable_target() {
  publish v1.2.0
  run_install_sudo "$TEST_TMP/target" || { cat "$TEST_TMP/err" >&2; fail "install.sh failed"; }
  assert_no_file "$TEST_TMP/sudo.log"
}

# Run install.sh into the read-only $TEST_TMP/target, with a PATH holding only
# the tools that the installer needs, so that no sudo is found.
run_install_without_sudo() {
  publish v1.2.0
  mkdir "$TEST_TMP/target"
  chmod 555 "$TEST_TMP/target"
  mkdir -p "$TEST_TMP/tools"
  ln -s "$TESTS_ROOTDIR/fixtures/github/curl" "$TEST_TMP/tools/curl"
  for tool in tar gzip sha256sum shasum mktemp rm cat grep sed date id mkdir chmod; do
    if command -v "$tool" >/dev/null 2>&1; then
      ln -s "$(command -v "$tool")" "$TEST_TMP/tools/$tool"
    fi
  done
  sh_bin=$(command -v sh)
  PATH="$TEST_TMP/tools" FAKE_GITHUB_LATEST=v1.2.0 FAKE_GITHUB_DOWNLOADS=$TEST_TMP/downloads \
    "$sh_bin" "$INSTALLER" "$@" "$TEST_TMP/target" > "$TEST_TMP/out" 2> "$TEST_TMP/err"
}

test_install_fails_without_sudo() {
  skip_as_root
  if run_install_without_sudo; then fail "install.sh should fail without sudo"; fi
  assert_contains "$TEST_TMP/err" "Cannot write to $TEST_TMP/target, and sudo command not found"
}

test_install_dry_run_without_sudo() {
  skip_as_root
  run_install_without_sudo -n || { cat "$TEST_TMP/err" >&2; fail "install.sh -n failed"; }
  assert_eq "v1.2.0" "$(cat "$TEST_TMP/out")"
  assert_contains "$TEST_TMP/err" "[WRN]"
  assert_contains "$TEST_TMP/err" "Cannot write to $TEST_TMP/target, and sudo command not found"
  assert_contains "$TEST_TMP/err" "would run: tar"
}

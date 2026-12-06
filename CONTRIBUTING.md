# Development Guidelines

This document contains notes about the internals of the implementation.

> [!TIP]
> The [orchestrator] takes few options.
> Run it with a `--`, all options after that separator will be blindly passed to the [runner],
> which is the script with most user-facing options.

  [orchestrator]: ./orchestrator.sh
  [runner]: ./runner.sh

## Signalling Between Processes

When environment isolation is turned on, i.e. when the variable `ORCHESTRATOR_ISOLATION` is turned on,
the processes will communicate through a common (temporary) directory created by the orchestrator
and stored in the variable `ORCHESTRATOR_ENVIRONMENT`.
Each runner loop will be associated to a separate sub-directory (the `RUNNER_ENVIRONMENT` variable)
and that directory is mounted into the microVM at `/_environment`.
This provides isolation between the different running loops.

Runners are identified using a loop iteration, e.g. `1`, `2`, etc. followed by a random string
(and separated by a `-` (dash sign)).
When [pools](./README.md#pools) are used, the loop iteration is prefixed with the name of the pool and a dash,
e.g. `large-1`, and counts from 1 in each pool.
This is why pool names cannot contain dashes.

The orchestrator loads the env files of each pool twice:
once in a subshell when starting, to check them, report their problems and read the number of runners and runtime;
then in the subshell of each loop, quietly, right before it is replaced by `runner.sh`, so that `$!` is its PID.
Loading files into the subshell keeps the settings of one pool away from the orchestrator and from other pools.

The orchestrator will wait for a file with the `.tkn` extension and named after the loop iteration,
i.e. independently of the random string.
That token file is set by the `entrypoint.sh` script running inside the microVM.
This file is created by the microVM once the runner has been registered, but not started, at GitHub.
It contains the result of the `token.sh` script, i.e. the runner registration token.

Each runner loop implemented in the `runner.sh` script is allocated a "secret" (a random string).
When a termination signal is caught inside the `entrypoint.sh` script inside the microVM,
a file with the same name (and location) as the token file, but the extension `.brk` -- for "break" --
is created with the content of the secret.
Once a microVM has ended, the `runner.sh` loop script will detect if the `.brk` file exists and contains the secret.
If it does, it will abort the loop -- instead of creating yet another runner.
Using a random secret is for security and to avoid that workflows are able to actually force end the runner loop.
Since the value of the secret is passed through the `.env` file that is automatically removed as soon as the microVM
has booted and is running the `entrypoint.sh` script, workflows are not able to break the external loop:
they are able to create files in the `/_environment` directory,
but they cannot know the value of the secret to put into the file to force the exiting handshake.

The same type of handshaking happens when the main runner loop is terminating.
In that case, a file containing the secret and ending with the `.trm` -- for "terminate" -- extension is created
in what the VM sees as the `/_environment` directory.
When such a file is present, the main `entrypoint.sh` script inside the VM will kill the GitHub runner process
and unregister it.
As for termination signals, it then creates the `.brk` file.

When a runner has reached the lifetime provided with the command-line option `-k`,
a file ending with the `.xpr` -- for "expire" -- extension is created instead.
The `entrypoint.sh` script then waits for the runner to be idle, i.e. for its job to end, if any,
before killing and unregistering it.
Idleness is read from the processes of the runner, so a job accepted at the very moment the runner is stopped
is still cancelled: neither the runner nor GitHub offer a way to stop accepting jobs first.
It does not create the `.brk` file: the `runner.sh` loop starts a new runner.
Without isolation, there is no directory to communicate through: the microVM is stopped,
even when its runner runs a job.

## Tests

Tests are plain POSIX shell, with no dependencies.
Run them with `tests/run.sh`, which runs all suites, or `tests/run.sh unit` (or `tests/run.sh tests/unit`),
or `tests/run.sh tests/smoke/runner.sh` for a single file.

- `tests/unit/` tests the helpers in `lib/`, and the scripts that run inside the microVMs:
  `docker/runner/token.sh` against a fake `curl` in `tests/fixtures/curl`,
  and `docker/runner/entrypoint.sh` against a fake runner installation in `tests/fixtures/runner`,
  where `config.sh` and `Runner.Listener` record how they are called.
  The entrypoint runs as the current user, without a docker daemon.
  These tests need `jq`, as `token.sh` does, and pass without running when it is not installed.
  `tests/unit/docker.sh` tests the docker CLI wrapper of the images, `docker/base/docker.sh`,
  against a fake client in `tests/fixtures/docker`.
  `tests/unit/workflows.sh` tests the helpers of the workflows, in `.github/workflows/helpers`:
  `version.sh` against a fake github.com in `tests/fixtures/github`,
  `build.sh` against a fake registry in `tests/fixtures/registry`, `release.sh` and `tap.sh`.
  `tests/unit/install.sh` tests the installer, `install/install.sh`, against the fake github.com,
  which serves archives built by the tests, and a fake `sudo` in `tests/fixtures/sudo`.
  The tests that need a read-only directory pass without running as root, to whom permissions do not apply.
- `tests/smoke/` runs the real `runner.sh` and `orchestrator.sh` end to end against a fake `podman` and `krun`
  from `tests/fixtures/bin`.
  The smoke tests pin the `podman+krun` runtime, so that a real `msb` on the host is never picked.
  A fake `msb`, in `tests/fixtures/msb`, is only put first in the PATH by the unit tests of the `msb` runtime.
  The fake podman simulates what `entrypoint.sh` does inside the microVM:
  it consumes the `.env` file and writes the `.tkn` and `.brk` files.
  Nothing is started, and neither the network nor KVM is needed.
  What the fake VM does depends on `FAKE_VM_MODE`: `ok` (the default), `brk`, `brkbad`, or `long`,
  where the microVM runs until stopped, or asked to terminate.
  Each test function sets it as it needs.
  `tests/run.sh` unsets it before every test, so setting it in your shell does not change the mode of a test run.

Each `test_*` function runs in its own subshell, with a fresh `$TEST_TMP` directory.

To skip tests, e.g. that cannot work in an environment, set `TESTS_SKIP` to a space-separated list of patterns,
matched against the `file:test` of every test, e.g. `TESTS_SKIP='unit/common.sh:test_random_* *:test_foo'`.
The file is relative to `tests/`, or absolute for test files elsewhere.

The scripts under test run with whatever `/bin/sh` is.
CI runs the tests with dash and bash on Ubuntu, and with busybox ash in Alpine, in parallel jobs.
[`helpers/tap.sh`][tap-sh] reads their TAP output: it adds the results to the summary of each job,
with the output of failed tests, and annotates failed tests at their definition.
To run them with ash locally:

```sh
podman run --rm -v "$PWD:/src:Z,ro" -w /src alpine:3.24 \
  sh -c 'apk add --no-cache jq >/dev/null && sh tests/run.sh'
```

Once changes are merged, and on demand, CI also runs the tests of the scripts that run on the host,
i.e. `lib/`, `runner.sh`, `orchestrator.sh` and `install/install.sh`, on macOS,
where `/bin/sh` is bash 3.2 and the tools are the BSD ones:

```sh
sh tests/run.sh tests/unit/common.sh tests/unit/env.sh tests/unit/microvm.sh tests/unit/install.sh smoke
```

macOS runners are slow to start.
On PRs, CI runs the same tests in a macOS-like Alpine container instead, which [`helpers/macos.sh`][macos-sh] prepares:
`/bin/sh` is bash 3.2, and the tools are those of [chimerautils], the FreeBSD userland that the macOS tools derive from.
This is close to macOS, not the same: the FreeBSD tools are more recent, `ps` is the one of procps-ng,
and the kernel is Linux.
To run it locally:

```sh
podman run --rm -v "$PWD:/src:Z,ro" -w /src docker.io/library/bash:3.2.57-alpine3.22 \
  sh .github/workflows/helpers/macos.sh
```

  [tap-sh]: ./.github/workflows/helpers/tap.sh
  [macos-sh]: ./.github/workflows/helpers/macos.sh
  [chimerautils]: https://github.com/chimera-linux/chimerautils

## Changes to the Installation Scripts

The installation of both images is handled by the [`base.sh`][base-sh] and [`install.sh`][install-sh].
The images install these scripts in a `bin/` directory next to `lib/`.
`docker/lib` is a symbolic link to `lib/`, so the scripts find their libraries the same way when run from the repository.
When making changes to these scripts, or to the [`docker.sh`][docker-sh] docker CLI wrapper,
you will need to wait for the results of the [`dev.yml`][dev-yml] workflow to finish
and for the resulting image to be published at the GHCR before being able to test.
The images will be published for amd64 only and with a tag named after the name of the branch.
Check out the "Inspect image" step of the `merge` job to collect the fully-qualified name of the image.
Once done, provide that name to the `-i` option of the [`runner.sh`][runner] script.

Note that when changing the logic of the "entrypoints", i.e. the scripts run at microVM initialisation,
you do not need to wait for the image to be created.
Instead, pass `-D /local` to the [`runner.sh`][runner] script.
This will mount the repository into the microVM at `/local`
and run the scripts of its [`docker/runner`][runner-dir] directory from there instead.
Which "entrypoint" to use is driven by the `RUNNER_ENTRYPOINT` variable in [`runner.sh`][runner].

  [base-sh]: ./docker/base/base.sh
  [install-sh]: ./docker/runner/install.sh
  [docker-sh]: ./docker/base/docker.sh
  [dev-yml]: ./.github/workflows/dev.yml
  [runner-dir]: ./docker/runner/

## Releases

Push a `vX.Y.Z` tag, or `vX.Y.Z-suffix` for a pre-release, to make a release:

```bash
git tag v1.2.0
git push origin v1.2.0
```

The [`release.yml`][release-yml] workflow creates a draft release for the tag, with generated notes.
It attaches `krumiru-v1.2.0.tar.gz` and its `SHA256SUMS` to the draft.
[`release.sh`][release-sh] builds the archive, with the version stamped in `lib/common.sh`, so that `-V` prints it.
Review the notes of the draft, then publish it on GitHub.

The assets are attached to the draft because no workflow runs while a release is a draft.
Once published, an immutable release refuses new assets.

A release published at once, e.g. from the GitHub UI, also gets its assets,
unless the repository has immutable releases.
The workflow never replaces the assets of a published release.
A rebuilt archive has another checksum, which would break the checks of those who downloaded it.
To rebuild the assets of a draft, e.g. after moving its tag, run:

```bash
gh workflow run release.yml -f tag=v1.2.0
```

The archive only holds the scripts that run on the host and their libraries.
`runner.sh -D` needs the [`docker/runner`][runner-dir] directory, so it only works from a clone of the repository.

  [release-yml]: ./.github/workflows/release.yml
  [release-sh]: ./.github/workflows/helpers/release.sh

## Cleanup

During development, many images might be created.
To clean them away, you can run one of the following commands.

When using the `msb` runtime (removes images not used by any sandbox):

```bash
msb image prune
```

When using the `krunvm` runtime:

```bash
buildah rmi $(buildah images --format '{{.ID}}')
```

When using `podman+krun`:

```bash
podman image rm $(podman images -q)
```

> [!WARNING]
> These commands will remove all unused images on your system.
> Make sure you don't need any of these images for other projects before running the cleanup.
> You may need to rebuild images for this project after cleanup.

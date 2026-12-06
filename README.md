<div align="center">

# krumiru

<img src="krumiru.svg" alt="krumiru logo: three krumiri biscuits" width="160">

**Ephemeral, fully isolated GitHub runners in fast-booting microVMs.**

</div>

<br>

krumiru, short for krun-based microVM runners, was called `gh-runner-krunvm` before.
It creates [self-hosted][self] (ephemeral) GitHub [runners] based on [libkrun].
[libkrun] creates [microVMs][microvm], so the project enables fully isolated [runners] inside your infrastruture.
MicroVMs boot fast, providing an experience close to running containers.
[libkrun] creates and starts VMs based on the multi-platform OCI images created for this project --
[ubuntu] (default) or [fedora].
The project will create [microVMs][microvm] using either [msb], [krunvm] or [krun][crun] and [podman].

![Demo][demo]

  [self]: https://docs.github.com/en/actions/hosting-your-own-runners/managing-self-hosted-runners/about-self-hosted-runners
  [runners]: https://docs.github.com/en/actions/using-github-hosted-runners/about-github-hosted-runners/about-github-hosted-runners
  [libkrun]: https://github.com/containers/libkrun
  [microvm]: https://github.com/infracloudio/awesome-microvm
  [ubuntu]: https://github.com/efrecon/krumiru/pkgs/container/krumiru-runner-ubuntu
  [fedora]: https://github.com/efrecon/krumiru/pkgs/container/krumiru-runner-fedora
  [msb]: https://github.com/superradcompany/microsandbox
  [krunvm]: https://github.com/containers/krunvm
  [crun]: https://github.com/containers/crun
  [podman]: https://github.com/containers/podman
  [demo]: https://raw.githubusercontent.com/efrecon/krumiru/main/demo/demo.gif


## Example

Provided you are at the root directory of this project, the following would create two runner loops (the `-n` option)
that are bound to *this* repository (the `efrecon/krumiru` principal).
Runners can also be registered at the `organization` or `enterprise` scope using the `-s` option.
In the example below, the value of the `-T` option should be an access [token][github-token].
In each loop, as soon as one job has been picked up and executed, a new pristine runner will be created and registered.

```bash
./orchestrator.sh -v -n 2 -- -T ghp_XXXX -p efrecon/krumiru
```

The project tries to have good default options and behaviour.
For example, nor the value of the token, nor the value of the runner registration token
will be visible to the workflows using your runners.
The default is to create far-less capable runners than the GitHub [runners], i.e. 1G or memory and 2 vCPUs.
Unless otherwise specified, runners have random names and carry labels with the name of the base repository,
e.g. `ubuntu` and `krunvm`.
The GitHub runner implementation will automatically add other labels in addition to those.

In the example above, the double-dash `--` separates options given to the user-facing [orchestrator]
from options to the loop implementation [runner] script.
All options appearing after the `--` will be blindly passed to the [runner] loop and script.
All scripts within the project accepts short options only and can either be controlled through options
or environment variables -- but CLI options have precedence.
Running scripts with the `-h` option will provide help and a list of those variables.
Variables starting with `ORCHESTRATOR_` will affect the behaviour of the [orchestrator],
while variables starting with `RUNNER_` will affect the behaviour of each [runner] (loop).

  [github-token]: #github-token


## Features

- Fully isolated GitHub [runners] on your [infrastructure][self], through microVM.
- container-like experience: microVMs boot quickly.
- No special network configuration
- Ephemeral runners, i.e. will start from a pristine "empty" state at each run.
- Secrets isolation to avoid leaking to workflows.
- Run on amd64 and arm64 platforms, probably able to run on macOS with [msb].
- Standard "medium-sized" base OS installations (node, python, PowerShell, dev tools, etc.)
- Run on top of any OCI image -- base "OS" separated from runner installation.
- Support for registration at the repository, organisation and enterprise level.
- Support for github.com, but also local installations of the forge.
- Ability to mount local directories to cache local runner-based requirements or critical software tools.
- Good compatibility with the regular GitHub [runners]: same user ID, member of the `docker` group,
  password-less `sudo`, etc.
- Supports [msb] ([microsandbox][msb]), [krunvm] or the [krun][crun] runtime under [podman].
  When no runtime is specified, `msb` is preferred when available.
- In theory, the main [ubuntu] and [fedora] images should be able to be used
  in more traditional container-based solutions -- perhaps [sysbox]?
  Reports and/or changes are welcome.
- Relaying of the container daemon logs to provide for improved debugging of complex workflows.
- [Follows][packages] the release pace of the main [runner][gh-runner] project.
  The `latest` images (the default) will be the latest release of the runner.
- Reads [configuration](#configuration-files) to store configuration in `git` and/or hide secrets.
- Several [pools](#pools) of runners from a single orchestrator,
  e.g. with different images, runtimes, vCPUs or memory, each with a label to target it.
- Prevents secrets to leak into sub-processes.
- [Automated](.github/workflows/release.yml) [releases] with download checksums.
- Comes with an [installer](#installation), user- or host- level.

[sysbox]: https://github.com/nestybox/sysbox
[releases]: https://github.com/efrecon/krumiru/releases
[packages]: https://github.com/efrecon?tab=packages&repo_name=krumiru
[gh-runner]: https://github.com/actions/runner


## Installation

Each [release][releases] has an archive with the scripts that run on the host,
i.e. the [orchestrator] and the [runner], and their libraries.
The [installer] downloads the archive of a release and checks it against its `SHA256SUMS`.
It then extracts it into a directory, or installs it onto the PATH.
It ends by printing the version of the installed scripts.

  [orchestrator]: ./orchestrator.sh
  [runner]: ./runner.sh
  [installer]: ./install/install.sh

### Into a directory

Give the target directory as an argument:

```bash
curl -fsSL https://raw.githubusercontent.com/efrecon/krumiru/main/install/install.sh |
  sh -s -- "$HOME/krumiru"
```

The target directory is created when it does not exist.
The installer uses `sudo` when it cannot write there, e.g. for `/opt/krumiru`.
`-n` is a dry run: it downloads and checks the release, but only logs what it would change on disk.
Pass `-r v1.2.0` before the directory to install another release, and `-h` to list all options:

```bash
curl -fsSL https://raw.githubusercontent.com/efrecon/krumiru/main/install/install.sh |
  sh -s -- -r v1.2.0 /opt/krumiru
```

### On the PATH

With `-i`, the directory is optional and the scripts are linked as `krumiru-orchestrator` and `krumiru-runner`.
Set `INSTALL_CMD_PREFIX` to change the `krumiru` prefix.
The installer warns when the PATH does not find the links.
For a user, the release goes to `$XDG_DATA_HOME/krumiru` and the links to `$XDG_BIN_HOME`,
i.e. `~/.local/share/krumiru` and `~/.local/bin` by default.
As root, they go to `/usr/local/share/krumiru` and `/usr/local/bin`, or under `INSTALL_PREFIX`:

```bash
curl -fsSL https://raw.githubusercontent.com/efrecon/krumiru/main/install/install.sh |
  sh -s -- -i
```

When installing with `-i`, use `krumiru-orchestrator` in all [examples](#example).

### Without the installer

Download the archive and its `SHA256SUMS`, check them, and extract the archive:

```bash
VERSION=v1.0.0  # Replace with the latest release
URL=https://github.com/efrecon/krumiru/releases/download/$VERSION
curl -fsSLO "$URL/krumiru-$VERSION.tar.gz"
curl -fsSLO "$URL/SHA256SUMS"
# On macOS, use shasum -a 256 -c instead of sha256sum -c
sha256sum -c SHA256SUMS && tar -xzf "krumiru-$VERSION.tar.gz"
cd "krumiru-$VERSION"
```

### In a container

[orchestrator.dockerfile][orchestrator-dockerfile] builds an image with the [orchestrator], the [runner]
and [msb], which is then the only runtime.
It is not one of the images that the microVMs boot, which the other dockerfiles under [docker][docker-dir] build.
`msb` runs each microVM as one of its processes, inside the container, and handles their network in userspace.
The container only needs the KVM device of the host:
no `--privileged`, no host network and no access to a container daemon.
The host must be Linux: Docker Desktop on macOS has no `/dev/kvm`.

[compose.yml][compose] is an example that reads the [PAT][github-token] from a file on the host,
through a [Docker secret][docker-secrets] and `RUNNER_PAT_FILE` (see [Configuration Files][config-files]):

```bash
RUNNER_PAT_PATH=$HOME/.config/krumiru.pat \
RUNNER_PRINCIPAL=efrecon/krumiru \
  docker compose up -d
```

This pulls the image `ghcr.io/efrecon/krumiru:latest`, the latest release.
Releases are also tagged with their version, e.g. `v1.2.0`, and `v1.2` follows the latest release of 1.2.
`main` follows the main branch.
Add `--build` to build the image from your clone instead.

Without compose, the arguments of the container are those of the [orchestrator]:

```bash
docker run -d --device /dev/kvm -v msb:/var/lib/microsandbox \
  -v "$HOME/.config/krumiru.env:/etc/krumiru.env:ro" \
  ghcr.io/efrecon/krumiru -v -n 2
```

- `msb` keeps its cache of runner images in `/var/lib/microsandbox`:
  keep it on a volume, or the large runner image is pulled again at every start.
- Stopping the container gives each runner `KRUMIRU_MSB_STOP_TIMEOUT` seconds (default `10`)
  to unregister from GitHub.
  Give the container more time than Docker's default 10 seconds, e.g. `docker stop -t 120`
  or `stop_grace_period` in compose, or runners are left registered at GitHub.
- Directories given to `-M` are paths inside the container: mount them from the host into the container first.
- The container runs as root.
  It has not been tested with another user, which would need access to `/dev/kvm`, e.g. with `--group-add`.
- To build the image yourself, run `docker build -f docker/orchestrator.dockerfile -t krumiru .`.
  Build arguments: `MSB_VERSION` picks the release of `msb`, `VERSION` is printed by `-V`.

[orchestrator-dockerfile]: ./docker/orchestrator.dockerfile
[docker-dir]: ./docker/
[compose]: ./compose.yml
[docker-secrets]: https://docs.docker.com/compose/how-tos/use-secrets/
[config-files]: #configuration-files

### Version

`./orchestrator.sh -V` and `./runner.sh -V` print the version of the release.
They print `dev` from a clone of this repository.


## Requirements

This project is coded in pure POSIX shell and has only been tested on Linux.
The images are automatically [built] both for amd64 and arm64.
On macOS, only [msb] is supported, on Apple Silicon: podman runs containers in a Linux VM of its own,
and [krunvm] is used behind `buildah unshare`, which requires Linux.
CI runs the tests of the scripts that run on the host on macOS, but no runner has been run there yet.
Reports and PRs are welcome.

Apart from the standard UNIX binary utilities, you will need the following installed on the host.
Installation is easiest on Fedora (see original [issue] for installation on older versions).

- `curl`
- `jq`
- A compatible runtime, i.e. either (in order of preference when auto-detecting):
  - [`msb`][msb], the microsandbox CLI, version 0.7.9 or later.
    Avoid versions 0.8.2 and 0.8.3:
    they cannot pull images pinned to the digest of a multi-platform index, as runners are.
  - `krun` and [`podman`][podman].
  - `krunvm`, its [requirements] and `buildah`

Note: When opting for `msb` or `krunvm`, you do not need `podman`.

With `msb`, sandboxes are created with `--net public`.
Jobs, which may be untrusted, can only reach the public internet, not hosts on private networks nor the host itself.
Set the `KRUMIRU_MSB_NET` environment variable to another profile to widen this,
e.g. `public,private` to also reach LAN hosts such as internal registries.
`all` also exposes the services of the host: avoid it unless you trust all jobs.

  [built]: https://github.com/efrecon/krumiru/blob/main/.github/workflows/images.yml
  [issue]: https://github.com/efrecon/krumiru/issues/22
  [requirements]: https://github.com/containers/krunvm#installation


## GitHub Token

The [runner] script requires a [PAT][pat] to register the runners at the principal.
The token is only used to request short-lived tokens from the repository, organisation or enterprise:
a [registration token][register] to register runners, and a [remove token][remove] to unregister them.
Both require the same permissions.
Its owner must be an administrator of the principal.
Give the token the following permissions, depending on the scope (`-s`) of the runners.
Nothing else is needed.

| Scope        | Classic token               | Fine-grained token                                              |
|--------------|-----------------------------|-----------------------------------------------------------------|
| `repo`       | `repo`                      | Repository permissions: *Administration*, read and write        |
| `org`        | `admin:org`                 | Organization permissions: *Self-hosted runners*, read and write |
| `enterprise` | `manage_runners:enterprise` | Not supported, use a classic token                              |

With a fine-grained token, choose the organisation or the owner of the repository as the *resource owner*.
Restrict access to the repository when using the `repo` scope.
The organisation might require fine-grained tokens to be approved before they can be used.
*Metadata* read access is always included.

  [pat]: https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens
  [register]: https://docs.github.com/en/rest/actions/self-hosted-runners#create-a-registration-token-for-a-repository
  [remove]: https://docs.github.com/en/rest/actions/self-hosted-runners#create-a-remove-token-for-a-repository


## Configuration Files

The [orchestrator] reads `ORCHESTRATOR_` and `RUNNER_` variables from env files before parsing its options.
It looks for `krumiru.env`, then `.krumiru.env`,
in each of `/etc`, `/usr/local/etc`, `$XDG_CONFIG_HOME` (default `~/.config`) and `$HOME`, in that order.
All files found are read, and later files override earlier ones.
Variables already in the environment take precedence over the files, and options over both.
Variables read from the files are exported, so the [runner] loops see them as well.
Secrets, i.e. `RUNNER_PAT`, `RUNNER_TOKEN` and `RUNNER_SECRET`, are an exception, wherever they come from:
only the [runner] loops get them, and no other command the scripts run, e.g. `podman` or `msb`.

Files contain `KEY=VALUE` lines, with optional `export`, quotes and `#` comments.
Values are never evaluated: `$HOME` stays `$HOME`.
Other variables are ignored, with a warning.

```bash
# ~/.config/krumiru.env
ORCHESTRATOR_RUNNERS=2
RUNNER_PRINCIPAL=efrecon/krumiru
RUNNER_PAT=ghp_XXXX
```

- A variable ending with `_FILE` sets the variable of the same name without the suffix
  to the content of the file it points to, trailing newlines removed.
  This is meant for [Docker secrets][docker-secrets], e.g. `RUNNER_PAT_FILE=/run/secrets/github_pat`.
  It works both in the environment and in the files, where relative paths are relative to the file itself.
  The rules above apply to the name without the suffix: `RUNNER_PAT_FILE` reads a secret,
  and a `RUNNER_PAT` in the environment wins over a `RUNNER_PAT_FILE` in a file.
  When both `RUNNER_PAT` and `RUNNER_PAT_FILE` are in the environment, `RUNNER_PAT` wins, with a warning,
  even when it is empty.
  [`runner.sh`][runner] also reads `RUNNER_` variables ending with `_FILE` from its environment.
- Restrict access to files that hold a token, e.g. `chmod 600`.
  The [orchestrator] warns when a file sets `RUNNER_PAT`, `RUNNER_TOKEN` or `RUNNER_SECRET` and others can read it,
  when others can write to a file, or when a file is owned by neither you nor root.
  It also warns when others can read or write a file that one of these secrets is read from,
  e.g. through `RUNNER_PAT_FILE`.
- Set `ORCHESTRATOR_PATH` (colon-separated directories) and `ORCHESTRATOR_ENVFILES` (space-separated names)
  in the environment to change where files are looked for.
  They cannot be set from the files.
- The [orchestrator] sets `RUNNER_PREFIX`, `RUNNER_VERBOSE`, `RUNNER_LOG` and `RUNNER_RUNTIME`
  from their `ORCHESTRATOR_` counterparts: set those instead.
  It also sets `RUNNER_POOL`, see [Pools](#pools).
- Reading files happens before options are parsed, so `-v` does not log which files are read.
  Set `ORCHESTRATOR_VERBOSE=1` in the environment for that.


## Pools

By default, all runner loops are alike.
To run different types of runners on the same host, e.g. small and large ones,
or some with another image or runtime, list *pools* in `ORCHESTRATOR_POOLS`, or with the repeatable `-P` option,
which replaces the pools of the files and the environment.
Each pool is configured by its own env file, `krumiru.d/<pool>.env`,
looked up in the same directories as `krumiru.env`.
A pool can also be given as the path to its env file, e.g. `-P ./gpu.env`: the pool is then called `gpu`.
Pool names are made of lowercase letters and digits only.

```bash
# /etc/krumiru.env: common to all pools
RUNNER_SCOPE=org
RUNNER_PRINCIPAL=acme
RUNNER_PAT_FILE=/etc/krumiru.pat
ORCHESTRATOR_POOLS="small large fedora"

# /etc/krumiru.d/small.env
ORCHESTRATOR_RUNNERS=4
RUNNER_CPUS=2
RUNNER_MEMORY=2048

# /etc/krumiru.d/large.env
ORCHESTRATOR_RUNNERS=1
RUNNER_CPUS=8
RUNNER_MEMORY=16384

# /etc/krumiru.d/fedora.env
ORCHESTRATOR_RUNNERS=2
ORCHESTRATOR_RUNTIME=podman+krun
RUNNER_IMAGE=ghcr.io/efrecon/krumiru-runner-fedora:latest
```

Runners carry the name of their pool as an additional label, whichever their other labels,
so workflows can pick a pool, e.g. `runs-on: [self-hosted, large]`.
Loops, their microVMs and their runners are named after their pool, e.g. `krumiru-large-1-xxxx`.
Loops of all pools are started one after the other, in the order of the pools.

- The files of a pool follow the format and rules of the [configuration files](#configuration-files),
  and can set `ORCHESTRATOR_RUNNERS`, `ORCHESTRATOR_RUNTIME` and `RUNNER_` variables only.
  Other `ORCHESTRATOR_` variables apply to all pools: they are ignored, with a warning.
- They override `krumiru.env`, but not the environment, nor options, which apply to all pools:
  `-n` sets the number of runners of every pool, and options after `--` are given to every [runner] loop.
  Keep what differs between pools out of the environment, e.g. out of the `environment` of compose.
  The same goes for secrets: a pool can have a `RUNNER_PAT` of its own, e.g. for another principal,
  unless `RUNNER_PAT` is in the environment.
- Pools can use different runtimes. When stopped, the [orchestrator] removes the microVMs of all of them.
- Pools are not checked against the resources of the host:
  the sum of the vCPUs and memory of all runners can exceed what the host has.
- With `msb`, every loop removes old images of its repository, keeping `RUNNER_KEEP`, see [runner].
  Pools that run different tags of the same repository can remove each other's images, which are then pulled again.
  Images in use are never removed.
  Increase `RUNNER_KEEP` for these pools, or use different repositories.
- The pool label is added by the `entrypoint.sh` of the runner images,
  starting with the images built from the version that introduced pools.
  Older images ignore it, unless `-I` is used, where they fail on the unknown `-P` option.

In a container, [compose.yml][compose] can carry the files of the pools as [configs][compose-configs]:

```yaml
services:
  orchestrator:
    environment:
      ORCHESTRATOR_POOLS: small large
    configs:
      - source: small
        target: /etc/krumiru.d/small.env
      - source: large
        target: /etc/krumiru.d/large.env

configs:
  small:
    content: |
      ORCHESTRATOR_RUNNERS=2
      RUNNER_CPUS=2
  large:
    content: |
      ORCHESTRATOR_RUNNERS=1
      RUNNER_CPUS=8
      RUNNER_MEMORY=16384
```

Remove `ORCHESTRATOR_RUNNERS` from the `environment` of the example then: it would win over the files of the pools.

  [compose-configs]: https://docs.docker.com/reference/compose-file/configs/


## Breaking Changes

### The project is now called krumiru

The project was called `gh-runner-krunvm`, and lives at [efrecon/krumiru][repo].
Nothing of the old name is kept: when upgrading from v0.2.0 or earlier, check the following.

- **Installer**: the scripts are linked as `krumiru-orchestrator` and `krumiru-runner`,
  instead of `ghr-orchestrator` and `ghr-runner`.
  The default target is `krumiru` in the data directory, e.g. `~/.local/share/krumiru`.
  Previous installations are left in place: remove the `ghr-*` links and the `gh-runner-krunvm` directory by hand.
  The installer cannot install releases before v0.3.0, as their archives are named `gh-runner-krunvm-<version>.tar.gz`.
  Download those [without the installer](#without-the-installer).
- **Configuration files**: the [orchestrator] reads `krumiru.env` and `.krumiru.env`,
  e.g. `~/.config/krumiru.env` or `/etc/krumiru.env`.
  Rename existing `gh-runner-krunvm.env` files, or keep the old names through `ORCHESTRATOR_ENVFILES`.
- **Environment variables**: `KRUNVM_RUNNER_MSB_NET`, `KRUNVM_RUNNER_MSB_STOP_TIMEOUT`
  and the other `KRUNVM_RUNNER_` variables are now `KRUMIRU_MSB_NET`, `KRUMIRU_MSB_STOP_TIMEOUT`, and so on.
  The old names are ignored.
- **Images**: the images are published under new names, and the old ones are no longer updated.

  | Before | Now |
  | --- | --- |
  | `ghcr.io/efrecon/runner-krunvm` | `ghcr.io/efrecon/krumiru` |
  | `ghcr.io/efrecon/runner-krunvm-<distro>` | `ghcr.io/efrecon/krumiru-runner-<distro>` |
  | `ghcr.io/efrecon/runner-krunvm-base-<distro>` | `ghcr.io/efrecon/krumiru-runner-base-<distro>` |

  The scripts are installed under `/opt/krumiru` in the images, instead of `/opt/gh-runner-krunvm`.
  As a result, the scripts only work with the new images.
  Rebuild custom runner images `FROM` a `krumiru-runner-base-<distro>` image,
  and update any `RUNNER_IMAGE` pointing to an old image.
- **Compose**: the project is called `krumiru`.
  Run `docker compose -p gh-runner-krunvm down` before upgrading.
  The cache of runner images starts empty, in the new `krumiru_msb` volume.
  Remove the old `gh-runner-krunvm_msb` volume.
- **microVM names**: microVMs are named `krumiru-<loop>-<id>` instead of `GH-runner-<loop>-<id>`.
  Set `ORCHESTRATOR_PREFIX`, or `RUNNER_PREFIX`, to `GH-runner` to keep the old names.
  The orchestrator no longer cleans up `GH-runner-*` microVMs left behind, e.g. by a crash: remove them by hand.
  The names of the runners at GitHub and their `krun` label do not change.

[repo]: https://github.com/efrecon/krumiru

### `msb` is the preferred runtime

When no runtime is given (no `-R` option, the default), the scripts now pick [`msb`][msb] first,
before `podman+krun` and `krunvm`.
Hosts that have `msb` installed, even for other purposes, switch to it on upgrade.
The log says which runtime was selected: look for `Automatically selected msb`.

To keep the previous behaviour, pass the runtime explicitly, e.g. `-R podman` to [`orchestrator.sh`][orchestrator]
or [`runner.sh`][runner], or set `ORCHESTRATOR_RUNTIME=podman` or `RUNNER_RUNTIME=podman`.

To migrate to `msb`, check the following:

- **Network**: contrary to `podman+krun` and `krunvm`, jobs can only reach the public internet by default.
  Jobs that reach internal hosts, e.g. private registries, need a wider profile in `KRUMIRU_MSB_NET`,
  see [Requirements][reqs].
- **Mounts**: `-M` mounts are passed to `msb create --volume`.
  The SELinux relabelling options `z` and `Z` are not supported by `msb` and are dropped; `ro` and `rw` are kept.
  Relative host directories that exist are made absolute.
  Any other source that is not an absolute path, e.g. `cache` when there is no `./cache`, is a named `msb` volume,
  and a warning is logged.
- **Images**: `msb` keeps its own image cache.
  The first run pulls the runner image again.
  Clean it with `msb image prune` rather than through `podman`.
  `msb` never refreshes a tag it already has in its cache.
  Instead, the image tag is resolved to the digest it points to at the registry,
  and runners are started from `image@sha256:...`, so a new version is only downloaded when the tag has moved.
  The tag is resolved again every `RUNNER_REFRESH` seconds (default `3600`, `0` for before every runner).
  When the tag has moved, older digests of the image are removed from the cache,
  except the `RUNNER_KEEP` (default `2`, `0` to keep all) most recently pulled ones, and the ones still in use.
  When the registry cannot be queried, e.g. a private image, the tag is used as is.
- **Stopping**: `msb stop` powers sandboxes off without giving their processes time to clean up.
  Instead, the entrypoint gets `TERM` first, so the runner can unregister from GitHub,
  and the sandbox is stopped once it has ended, or after `KRUMIRU_MSB_STOP_TIMEOUT` seconds (default `10`).
  A sandbox that does not stop within the same time is killed.
  The entrypoint runs as a detached `msb` job: interrupting the scripts, e.g. with `ctrl+c`,
  does not kill it before it has unregistered.

[reqs]: #requirements


## Limitations

- Linux host installation easiest on Fedora
- Inside the runners: Docker not supported.
  Replaced by `podman` in [emulation] mode.
- Inside the runners: No support for docker network,
  containers run in "host" (but: inside the microVM) networking mode only.
  This is alleviated by a docker [shim][docker-sh]

[emulation]: https://docs.podman.io/en/latest/markdown/podman-system-service.1.html
[docker-sh]: https://github.com/efrecon/krumiru/blob/main/docker/base/docker.sh


## Architecture and Design

The [orchestrator] creates as many loops of ephemeral runners as requested, in one or several [pools](#pools).
These loops are implemented as part of the [runner.sh][runner] script:
the script will create a microVM based on the default image (see below), memory and vCPU requirement.
It will then start that microVM using `msb`, `krunvm` or `podman`
and the VM will start an (ephemeral) GitHub [runner][self].
As soon as a job has been executed on that runner, the microVM will end and a new will be created.

The OCI image is built in two parts:

- The base images -- [fedora][dockerfile-fedora] and [ubuntu][dockerfile-ubuntu] -- install a minimal set of binaries
  and packages, both the ones necessary to execute the runner, but also a sane minimal default for workflows.
  Regular GitHub [runners] have a wide number of installed packages.
  The base images have much less.
- The [main][dockerfile] installs the runner binaries and scripts
  and creates a directory structure that is used by the rest of the project.

Images contain the latest release of the GitHub runner.
They are built at every change to the `main` branch that touches what they are built from,
at night as soon as a new runner version is released,
and every week to pick up security updates of the OS.
They are tagged with:

- `latest` (and `main`): the latest build, i.e. latest runner and latest code.
  `runner.sh` uses `ghcr.io/efrecon/krumiru-runner-ubuntu:latest` by default.
  Each runner pulls its image again before it starts, so runners on `latest` move to new runner versions on their own.
  With `msb`, this happens at most `RUNNER_REFRESH` seconds after the image is published.
- The version of the runner, e.g. `v2.338.2`: the latest build with that runner version.
- The version of the runner and the short commit of this project, e.g. `v2.338.2-1a2b3c4`:
  the latest build of that commit with that runner version.
  Commits that do not change the images get it only from the nightly, weekly or manual builds.
  This tag still moves when the same commit is built again, e.g. by the weekly build for OS security updates.

Use `-i` to pick another image or tag.
You can use this to warm up your runners and minimize runtime, for [example].
Tags move: to pin an exact image, use its digest instead, e.g. `ghcr.io/efrecon/krumiru-runner-ubuntu@sha256:<digest>`.
Find the digest of a tag with `docker buildx imagetools inspect` or `skopeo inspect`.

As Docker-in-Docker does not work in krunvm microVMs, the base image installs podman and associated binaries.
This should be transparent to the workflows as podman will be run in the background, in compatibility mode,
and listening to the Docker socket at its standard location.
The Docker client (and compose and buildx plugins) are however installed on the base image.
This is to ensure that most workflows should work without changes.
The microVM also limits to running containers with the `--network host` option.
This is made transparent through a docker CLI [wrapper][docker-sh]
that will automatically add this option to all (relevant) commands.

When the microVM starts, the [entrypoint.sh][entrypoint] script will be started.
This script will pick its options using an `.env` file, shared from the host.
The file will be sourced and removed at once.
This ensures that secrets are not leaked to the workflows through the process table or a file.
Upon start, the script will [request][token-sh] a runner token, configure the runner
and then start the actions runner .NET implementation, under the `runner` user.
The `runner` user shares the same id as the one at GitHub and is also a member of the `docker` group.
Similarily to GitHub runners, the user is capable of `sudo` without a password.

Runner tokens are written to the directory that is shared with the host.
This is used during initial synchronisation,
to avoid starting up several runners at the same time from the main orchestrator loop.
The tokens are automatically removed as soon as the runner is up,
they are also protected so that the `runner` user cannot read their content.

  [dockerfile-fedora]: https://github.com/efrecon/krumiru/blob/main/docker/base.fedora.dockerfile
  [dockerfile-ubuntu]: https://github.com/efrecon/krumiru/blob/main/docker/base.ubuntu.dockerfile
  [dockerfile]: https://github.com/efrecon/krumiru/blob/main/docker/runner.dockerfile
  [example]: https://github.com/gpsgate/github-runner
  [entrypoint]: https://github.com/efrecon/krumiru/blob/main/docker/runner/entrypoint.sh
  [token-sh]: https://github.com/efrecon/krumiru/blob/main/docker/runner/token.sh


## History

This project was written to control my anxeity to face my daughter's newly discovered eating disorder
and start helping her out of it.
It started as a rewrite of [this] project after having failed to run those images
inside the microVMs generated by [krunvm].

  [this]: https://github.com/myoung34/docker-github-actions-runner

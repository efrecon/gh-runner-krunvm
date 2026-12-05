# Docker Images

This directory builds two unrelated kinds of images.
Don't confuse them:

- The **orchestrator image** runs on the host.
  It starts and supervises the runners.
- The **runner images** are what each runner microVM boots.
  The orchestrator runs them, it never runs inside them.

```text
host
└── container from orchestrator.dockerfile: orchestrator.sh, msb
    ├── microVM from runner.dockerfile: GitHub runner, one job
    └── microVM from runner.dockerfile: GitHub runner, one job
```

All images are built from the root of the repository, which is the build context:

```bash
docker build -f docker/<name>.dockerfile .
```

Each dockerfile has a `<name>.dockerfile.dockerignore` next to it, which restricts the context to what its image copies.
Add a path there when a dockerfile starts copying it.

## Orchestrator Image

| File | Purpose |
| --- | --- |
| `orchestrator.dockerfile` | [orchestrator.sh][orchestrator] and [runner.sh][runner], with `msb` as only runtime |
| `orchestrator/` | Scripts used while building the image: `msb.sh` installs `msb` and its `libkrunfw` |

This image is for the host side only.
It needs the KVM device of the host, and nothing else: `msb` runs each microVM as one of its own processes.
See [In a container][container] for how to run it, and [compose.yml][compose] for an example.
The [orchestrator workflow][workflow] publishes it as `ghcr.io/efrecon/runner-krunvm`, for amd64 and arm64.
Each release gets its version tag, e.g. `v1.2.0`.
`v1.2` follows the latest release of 1.2, and `latest` the latest release.
Pushes to `main` that change what the image is built from get `main` and `main-<short commit>`.
To build it locally:

```bash
docker build -f docker/orchestrator.dockerfile -t runner-krunvm .
```

  [orchestrator]: ../orchestrator.sh
  [runner]: ../runner.sh
  [container]: ../README.md#in-a-container
  [compose]: ../compose.yml
  [workflow]: ../.github/workflows/orchestrator.yml

## Runner Images

| File | Purpose |
| --- | --- |
| `base.ubuntu.dockerfile` | Base for the Ubuntu runner: packages for the runner and workflows, the Docker CLI, podman |
| `base.fedora.dockerfile` | Same, on Fedora |
| `base/` | Scripts and files of the base images: `base.sh`, the `docker` wrapper, `containers.conf` |
| `runner.dockerfile` | Adds the GitHub runner and its entrypoint on top of one of the base images |
| `runner/` | Scripts of the runner image: `install.sh`, `entrypoint.sh`, `token.sh` |

These are the images that the orchestrator boots, one microVM per job.
Pick one with `RUNNER_IMAGE`, or with the `-i` option of `runner.sh`.
They are built in two stages:
the base images change rarely, and `runner.dockerfile` builds on one of them, chosen with `--build-arg DISTRO=`.
The [images workflow][images] publishes them as `ghcr.io/efrecon/runner-krunvm-base-<distro>`
and `ghcr.io/efrecon/runner-krunvm-<distro>`.
They are large: several gigabytes each.

```bash
docker build -f docker/base.ubuntu.dockerfile -t runner-krunvm-base-ubuntu .
docker build -f docker/runner.dockerfile --build-arg DISTRO=ubuntu -t runner-krunvm-ubuntu .
```

The second command builds on the published base image.
Use `BASE_REGISTRY`, `BASE_NAMESPACE` and `VERSION` to build on another one.
The `COPY` lines of these dockerfiles must list the `lib/` modules that their scripts load,
which [tests/unit/workflows.sh][test] checks.

  [images]: ../.github/workflows/images.yml
  [test]: ../tests/unit/workflows.sh

## Shared Files

`lib` is a link to the `lib/` directory at the root of the repository, so that the scripts here find their modules
at the same relative path as in the images.

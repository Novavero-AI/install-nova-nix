# Install nova-nix in GitHub Actions

The `Novavero-AI/install-nova-nix` action installs a released nova-nix on a
runner. It downloads the release archive, checks it against the release's
`SHA256SUMS`, puts nova-nix on `PATH` and sets up the store. It needs no
Haskell toolchain.

```yaml
steps:
  - uses: Novavero-AI/install-nova-nix@v1
  - run: nova-nix eval --expr '1 + 2'
```

nova-nix is on `PATH` in the steps after the action.

## Runners

The action installs on four combinations of operating system and
architecture, from three release archives:

| Runner | Architecture | Hosted runner | Archive |
| --- | --- | --- | --- |
| Linux | x64 | `ubuntu-latest` | `nova-nix-linux-x64.tar.gz` |
| macOS | arm64 | `macos-latest` | `nova-nix-macos-arm64.tar.gz` |
| Windows | x64 | `windows-latest` | `nova-nix-windows-x64.zip` |
| Windows | arm64 | `windows-11-arm` | `nova-nix-windows-x64.zip` |

Windows on Arm installs the x64 archive, which Windows 11 runs under
emulation. On any other combination, such as Linux on Arm or macOS on Intel,
the step fails with an error that names the platform, before it downloads
anything.

Each build runs only where its libraries are. The Linux build needs glibc
2.38 or newer, zlib and GMP. The macOS build needs macOS 26
or newer. The Windows build needs only the Windows system DLLs.

The action's download steps use `bash`, `curl`, `awk`, `sha256sum` or
`shasum`, and `tar` (`7z` on Windows). On Linux and macOS the store setup uses
`sudo`, which must not ask for a password unless `/nix` is already yours.
GitHub's hosted runners have these.

## Inputs

| Name | Description | Required | Default |
| --- | --- | --- | --- |
| `version` | The release to install, with or without a leading `v`, such as `0.14.0.0`, or `latest` for the most recent release | No | `latest` |

A `version` that is neither `latest` nor a release number fails the step
before anything is downloaded. One that names no release, or a release
without the archive for the runner, fails the step at the download with an
error that says so.

To pin a release:

```yaml
- uses: Novavero-AI/install-nova-nix@v1
  with:
    version: 0.14.0.0
```

`latest` is read when the step runs. The action downloads the archive and the
checksums in two requests, so a release published between them can fail the
step. Pin `version` for an install that does not change under you.

## Outputs

| Name | Description |
| --- | --- |
| `bin-dir` | The directory added to `PATH`, holding the `nova-nix` executable |
| `archive` | The name of the release asset that was installed |

To read them, give the step an `id`:

```yaml
- uses: Novavero-AI/install-nova-nix@v1
  id: nova
- run: echo "Installed ${ARCHIVE} in ${BIN_DIR}"
  shell: bash
  env:
    ARCHIVE: ${{ steps.nova.outputs.archive }}
    BIN_DIR: ${{ steps.nova.outputs.bin-dir }}
```

## What it sets up

nova-nix is unpacked under `RUNNER_TEMP`. The action adds its `bin/` to
`PATH`, and ahead of it the default profile's `.nix-profile/bin` in the home
(`USERPROFILE` on Windows), where nova-nix links the programs of the packages
you add to a profile. It edits no shell startup file and no user `Path`.

The action sets up the store where nova-nix looks for it, `/nix` on Linux and
macOS and `C:\nix` on Windows, so a command needs no `--store` flag except
where upstream Nix already manages `/nix/store`. If a `/nix` that is not yours
holds anything, the step fails and leaves it as it was. The store's checks are
in [the README](../../README.md#the-store).

## Install on every runner

A matrix runs the same steps on all four:

```yaml
jobs:
  evaluate:
    strategy:
      fail-fast: false
      matrix:
        os: [ubuntu-latest, macos-latest, windows-latest, windows-11-arm]
    runs-on: ${{ matrix.os }}
    steps:
      - uses: Novavero-AI/install-nova-nix@v1
      - run: nova-nix eval --strict --expr 'builtins.map (x: x * x) [ 1 2 3 ]'
        shell: bash
```

## Build a package

The package recipes are [nova-pkgs](https://github.com/Novavero-AI/nova-pkgs),
which target Windows, so the job runs on a Windows runner. nova-nix 0.14.0.0
and later find `<nova-pkgs>` on their default search path and substitute from
cache.novavero.ai, so the build needs no checkout and no flag:

```yaml
name: Build
on: push

jobs:
  build:
    runs-on: windows-latest
    steps:
      - uses: Novavero-AI/install-nova-nix@v1
      - run: nova-nix build '<nova-pkgs>' -A hello
        shell: bash
```

`-A hello` picks GNU Hello from the package set. The build downloads what the
cache holds, builds anything it lacks, and links the output from `result` in
the working directory.

## Where to go next

- [The command-line reference](https://novavero.ai/docs/nova-nix/cli): every
  nova-nix command and flag.
- [nova-pkgs](https://github.com/Novavero-AI/nova-pkgs#readme): the packages
  it holds and pinning it in a project.
- [The README](../../README.md): installing on your own machine, and
  upgrading and uninstalling.

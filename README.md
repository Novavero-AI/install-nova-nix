# install-nova-nix

[![Test](https://github.com/Novavero-AI/install-nova-nix/actions/workflows/test.yml/badge.svg)](https://github.com/Novavero-AI/install-nova-nix/actions/workflows/test.yml)
[![Version](https://img.shields.io/github/v/tag/Novavero-AI/install-nova-nix?label=version&color=purple)](https://github.com/Novavero-AI/install-nova-nix/tags)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

Install [nova-nix](https://github.com/Novavero-AI/nova-nix) on a machine, or in
a GitHub Actions workflow. Both download a release archive, check it against
the release's published checksums, put it on `PATH` and set up the store. No
Haskell toolchain is needed.

For what to do with nova-nix once it is installed, see
[its README](https://github.com/Novavero-AI/nova-nix#readme).

## On a machine

Windows, in PowerShell:

```powershell
irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1 | iex
```

macOS and Linux:

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh
```

The script downloads a release, checks it against the release's `SHA256SUMS`,
unpacks it in a temporary folder, runs that release's
[`nova-nix self install`](https://novavero.ai/docs/nova-nix/cli#self-install)
and removes the folder. nova-nix says what it will do and asks first, where
Enter is yes. Without a terminal to ask in, it changes nothing unless the yes
flag is given. Run the script as yourself, not with `sudo`: nova-nix asks for
root or administrator rights where it needs them. Then open a new terminal:

```console
$ nova-nix eval --expr '1 + 2'
3
```

nova-nix, and the programs of the packages you add to its default profile, are
in:

| | macOS and Linux | Windows |
| --- | --- | --- |
| nova-nix | `~/.nova-nix` | `%LOCALAPPDATA%\Programs\nova-nix` |
| Default profile | `~/.nix-profile/bin` | `%USERPROFILE%\.nix-profile\bin` |

Both directories go on `PATH`, the profile's first.

### The store

The install sets up the store where nova-nix looks for it, so no command needs
`--store`: `/nix` on Linux, `/nix` on an APFS volume of its own on macOS,
encrypted where FileVault is on, and `C:\nix` on Windows. Where upstream Nix
already manages `/nix/store`, it is left alone, and nova-nix needs a store of its
own through `--store`. The reference for
[`self install`](https://novavero.ai/docs/nova-nix/cli#self-install) says who
owns the store and what is refused, and
[The store](https://github.com/Novavero-AI/nova-nix/blob/main/docs/reference/store.md) what each system
needs of it.

### The store on another disk

On Windows the store can live on another disk and keep its path, so what you
build and download stays the same as what the binary cache holds. Mount an NTFS
volume of that disk at `C:\nix`, and nowhere else. A junction at `C:\nix` and a
volume that is mounted anywhere else are refused, and the folder and the
volume's root must each pass the checks that the reference for
[`self install`](https://novavero.ai/docs/nova-nix/cli#self-install) lists.

A volume is mounted only in an empty folder, so move a store already in
`C:\nix` aside first.

The steps need an administrator:

- Where the account the store is for is an administrator, run them all in
  PowerShell started as an administrator, signed in as that account.
- Where it is not, run steps 1 and 5 as that account and steps 2 to 4 as an
  administrator. In step 3 give the root to that account rather than to
  Administrators (`icacls $root /setowner <account>`). The install, run as that
  account, writes the root's permissions, which only its owner or an
  administrator may.

1. Make `C:\nix`, empty, with the store's permissions:

   ```powershell
   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -StoreOnly
   ```

2. Make the volume, with a drive letter for the next step, and mount it at
   `C:\nix`. This one takes all the free space of disk 1; `Get-Disk` lists the
   disks. Initialise a new disk first, with
   `Initialize-Disk -Number 1 -PartitionStyle GPT`.

   ```powershell
   $partition = New-Partition -DiskNumber 1 -UseMaximumSize -AssignDriveLetter
   $partition | Format-Volume -FileSystem NTFS -NewFileSystemLabel nix
   $partition | Add-PartitionAccessPath -AccessPath C:\nix\
   $root = "$($partition.DriveLetter):\"
   ```

3. Give the volume's root to Administrators, and take away the grants that let
   other accounts change what is in it. nova-nix refuses a new volume's root
   for each of these:

   - It belongs to the account that formatted it, NETWORK SERVICE for
     `Format-Volume`.
   - CREATOR OWNER's entry gives whoever creates a file or folder in it full
     control of what they create.
   - Users may create folders in it, and files in those folders.
   - Formatted another way, it can also let Authenticated Users, every signed-in
     user, modify it.

   `icacls` given `C:\nix` works on the folder itself, so name the root by its
   drive letter:

   ```powershell
   icacls $root /setowner *S-1-5-32-544
   icacls $root /remove:g *S-1-3-0 *S-1-5-32-545 *S-1-5-11
   ```

   The install then gives the root the store's permissions, which let Users
   read and run what it holds again. A volume formatted elsewhere may carry
   other grants; nova-nix names each one it refuses.

4. Take the drive letter away, so the store has one path:

   ```powershell
   $partition | Remove-PartitionAccessPath -AccessPath $root
   ```

5. Install as above. A refusal names what another account can still own or
   change, or the volume's other path.

The volume's permissions protect the store only while the disk is attached to
this machine: anyone who attaches it to another machine can change what it
holds. To carry builds between machines on a removable disk, use it as a binary
cache rather than as the store.

`-Uninstall -RemoveStore` removes the store from the volume and leaves the
volume mounted at `C:\nix`.

A virtual disk (a `.vhdx` file) can hold the store as a disk does. Keep its
image file as closed as the store: whoever can change the file can change the
store while the disk is detached.

Give the account the store is for full control of the image file before you
attach the disk, or detach it and attach it again once you have. Windows checks
every open of a file on the attached disk against the file's own permissions,
and against those the image file had when the disk was attached. nova-nix opens
each path it adds to the store to set that path's owner and permissions, which
Modify does not allow.

### For every user

The daemon flag installs nova-nix for every user of the machine, with
nova-nix's daemon, or on Windows its service, which builds for them and serves
them the store. On Linux and macOS:

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --daemon
```

On Windows:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Daemon
```

[Install nova-nix for every user](docs/guides/multi-user.md) says more.

### Versions and upgrades

Arguments go after the script block on Windows, or after `sh -s --`:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Version 0.27.0.0
```

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --version 0.27.0.0
```

| `install.sh` | `install.ps1` | Does |
| --- | --- | --- |
| `--daemon` | `-Daemon` | Installs nova-nix [for every user](#for-every-user) of the machine. With uninstall, removes that install. |
| `--version VERSION` | `-Version VERSION` | Uses this release rather than the latest. |
| `--from DIR` | `-From DIR` | Uses the archive in `DIR`, checked against `DIR`'s `SHA256SUMS`, rather than downloading it. Not with the version flag. |
| `--store-only` | `-StoreOnly` | Sets up the store and installs nothing. |
| `--uninstall` | `-Uninstall` | Removes nova-nix. The store stays. |
| `--remove-store` | `-RemoveStore` | With uninstall, removes the store too, and the profiles and caches nova-nix keeps for this user. |
| `--yes` | `-Yes` | Goes ahead without asking. |

The scripts run releases from 0.26.0.0 on Windows and from 0.27.0.0 on Linux
and macOS. The scripts of v1.9.2 of this repository install earlier ones:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1.9.2/install.ps1))) -Version 0.25.0.0
```

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1.9.2/install.sh | sh -s -- --version 0.26.0.0
```

On macOS the script of v1.9.2 does not install over a store that nova-nix
0.27.0.0 or later set up. Remove that store first, with
`nova-nix self uninstall --remove-store`.

[`nova-nix self upgrade`](https://novavero.ai/docs/nova-nix/guides/upgrade)
puts the newest release, or the one you name, in the place of the one you have.
Running the script again does the same, and also works on a release that has no
`self upgrade`.

### Uninstall

```sh
nova-nix self uninstall
```

It says what it will remove and asks first. The store stays, and
`--remove-store` removes it too. For an install for every user, add `--daemon`.
On Windows the install is also listed in Installed apps. The reference for
[`self uninstall`](https://novavero.ai/docs/nova-nix/cli#self-uninstall) says
what goes and what stays.

Where nova-nix does not run, has no `self uninstall` or is gone and left its
store, the script removes it with the release it downloads. For a store that was
left, add `--remove-store` (`-RemoveStore`), and for an install for every user,
`--daemon` (`-Daemon`):

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --uninstall
```

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Uninstall
```

## In GitHub Actions

```yaml
steps:
  - uses: Novavero-AI/install-nova-nix@v1
  - run: nova-nix eval --expr '1 + 2'
```

The action installs a release on a runner, checks it against the release's
checksums, puts nova-nix on `PATH` and sets up the store, with the same checks
as on a machine. [Install nova-nix in GitHub
Actions](docs/guides/github-actions.md) covers its runners, inputs and outputs,
pinning a version and building a package.

## Platform support

| Platform | Runner | Archive |
| --- | --- | --- |
| Windows x64 | `windows-latest` | `nova-nix-windows-x64.zip` |
| Windows arm64 | `windows-11-arm` | `nova-nix-windows-x64.zip` |
| macOS arm64 | `macos-latest` | `nova-nix-macos-arm64.tar.gz` |
| Linux x64 | `ubuntu-latest` | `nova-nix-linux-x64.tar.gz` |

nova-nix publishes one archive each for Windows, macOS and Linux, built on the
runner image GitHub calls latest for it, so those three are all that exist. On
any platform not in the table the installers and the action fail with an error
naming it, rather than with a 404 from the download. Windows on Arm takes the
x64 archive, which Windows 11 runs under emulation; Windows 10 on Arm cannot
run it.

## What it installs

The archive unpacks to a single directory holding `bin/`, `share/`, on Linux and
macOS `etc/`, on Linux `libexec/`, and nova-nix's README, license and notices.
Only `bin/` goes on `PATH`.

- `bin/`: the `nova-nix` executable and `nova-nix-sandbox`, the sandbox's
  helper, which nova-nix finds beside itself.
- `share/`: the bundled `<nix/*>` search path, and
  `nova-nix/develop/get-env.sh`. The search path is resolved relative to the
  executable, which is what lets an installed nova-nix build rather than only
  evaluate. `nova-nix develop` and `print-dev-env` run the script to capture a
  derivation's build environment.
- `etc/profile.d/`, on Linux and macOS: the scripts that a shell's startup file
  reads to set `PATH`.
- `libexec/`, on Linux: the shell a sandboxed build runs as `/bin/sh`, and
  `pasta`, which gives a sandboxed fixed-output build, such as a download, a
  network namespace of its own.

What each build of the executable needs from the system:

| Build | Needs |
| --- | --- |
| Windows | Only the Windows system DLLs |
| Linux | glibc 2.38 or newer, zlib and GMP, loaded dynamically |
| macOS | macOS 26 or newer. It loads only libraries macOS ships, from `/usr/lib` and `/System/Library/Frameworks` |

This repository's tests run the executable on each of the hosted runners
[above](#platform-support).

An install for every user puts the same directory in `/nix/var/nova-nix`, or in
`C:\Program Files\nova-nix` on Windows, and its `bin/` on every user's `PATH`.
There only root can change it, or on Windows only administrators.

## Checksums

The archive is checked against its release's `SHA256SUMS` before anything is
unpacked. A truncated or corrupted download, or an archive that does not match
its release's checksum, is refused before anything changes. The checksums come
from the same release as the archive, so this shows the download is intact, not
who published it.

The installers read the latest release's version once and download both files
from that release. The action's `latest` can fail when a release is published
between its two downloads; pin `version` for a reproducible install.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Planned work is on the [Nova
roadmap](https://github.com/orgs/Novavero-AI/projects/1). Report security issues
privately through [GitHub's vulnerability
reporting](https://github.com/Novavero-AI/install-nova-nix/security/advisories/new),
not in a public issue.

## License

[Apache-2.0](LICENSE). Copyright 2026 Novavero AI Inc. and contributors; see
[NOTICE](NOTICE).

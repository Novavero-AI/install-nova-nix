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

Run it as yourself, not with `sudo`: it asks for your password when a step
needs root. On Windows the script downloads the release, checks it and starts
it, and nova-nix installs itself: it says what it will do and asks first, where
Enter is yes. Then open a new terminal:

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

On `PATH` the profile's directory comes first, then nova-nix's `bin/`. On
Windows both go in your user `Path`. Elsewhere they go in:

- `~/.profile` and the bash startup files you have
- `~/.zshenv` when zsh is installed, and `$ZDOTDIR/.zshenv` when that is
  another file
- fish's `conf.d` when fish is installed

### The store

The installer sets up the store where nova-nix looks for it, so no command
needs `--store`:

- **Linux**: `/nix`, created with `sudo` and owned by you.
- **macOS**: `/nix`, on a case-sensitive APFS volume of its own named
  `nova-nix Store`, created with `sudo` on the disk `/` is on.
  `/etc/synthetic.conf` makes the mount point. A LaunchDaemon mounts the volume
  there at boot with the options `/etc/fstab` gives it, as upstream Nix's
  installer does. The volume is not encrypted, even when FileVault is on.
- **Windows**: `C:\nix`, created so that only you, SYSTEM and Administrators
  can change it. nova-nix makes symbolic links, which Windows allows only in
  Developer Mode (Settings, For developers) or an elevated shell. A build whose
  own files have paths of 260 characters or more needs Windows' long path
  setting, which is off on a new machine. nova-nix says what is missing, and
  gives the command for the long path setting.

Where upstream Nix already manages `/nix/store`, the installer leaves it alone,
and nova-nix needs a store of its own through `--store`.

#### The ownership check

An install, and an uninstall that removes the store, first checks that the store
is yours. A store that is not yours, or whose owner cannot be read, is left
alone, and nothing is changed.

On Linux and macOS:

- `/nix` and everything in its store must be yours and writable by no one else.
- `/nix` must not be a link.
- On Linux, a `/nix` of root's that holds nothing at all is given to you.
- On macOS, the root of a store volume this installer recorded is given to you
  when it is root's and holds only entries macOS makes there itself. Those are
  left as they are.

On Windows nova-nix makes the check, by the rules its reference gives for
[`self install`](https://novavero.ai/docs/nova-nix/cli#self-install) and
[`self uninstall`](https://novavero.ai/docs/nova-nix/cli#self-uninstall).

A `C:\nix` that nova-nix 0.10.0.0 or earlier made itself is refused, since it
carries the drive root's grant of modify to every signed-in user. Move it aside,
and nova-nix makes a new one. One that nova-nix 0.11.0.0 or later made lets
other users change nothing, and is accepted.

### The store on another disk

On Windows the store can live on another disk and keep its path, so what you
build and download stays the same as what the binary cache holds. Mount an NTFS
volume of that disk at `C:\nix`, and nowhere else. A junction at `C:\nix` and a
volume that is mounted anywhere else are refused, and the folder and the
volume's root must each pass [the ownership check](#the-ownership-check), as
the reference for [`self install`](https://novavero.ai/docs/nova-nix/cli#self-install) says.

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

The daemon flag installs nova-nix for every user of the machine and starts
nova-nix's daemon, which builds for them and serves them the store. On Linux and
macOS:

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --daemon
```

On Windows, where the daemon is nova-nix's Windows service, and Windows asks for
administrator rights:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Daemon
```

[Install nova-nix for every user](docs/guides/multi-user.md)
covers what it sets up, upgrading, and moving from an install for one user.

### Versions and upgrades

Arguments go after the script block on Windows, or after `sh -s --`:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Version 0.26.0.0
```

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --version 0.26.0.0
```

| `install.sh` | `install.ps1` | Does |
| --- | --- | --- |
| `--daemon` | `-Daemon` | Installs nova-nix [for every user](#for-every-user) of the machine. With uninstall, removes that install. Not with the store-only flag. |
| `--version VERSION` | `-Version VERSION` | Installs this release rather than the latest. On Windows, 0.26.0.0 or later. |
| `--from DIR` | `-From DIR` | Installs the archive in `DIR`, checked against `DIR`'s `SHA256SUMS`, rather than downloading it. Not with the version flag. On Windows, a release 0.26.0.0 or later. |
| `--store-only` | `-StoreOnly` | Sets up the store and installs nothing. |
| `--uninstall` | `-Uninstall` | Removes nova-nix and the `PATH` entries its install added, and on Windows its entry in Installed apps. The store stays. |
| `--remove-store` | `-RemoveStore` | With uninstall, removes the store and what was set up for it, and the profiles and caches nova-nix keeps for this user. |
| | `-Yes` | Goes ahead without asking. Without a terminal to ask in, nothing is changed unless it is given. |

A Windows release before 0.26.0.0 is installed by the script of v1.9.2 of this
repository:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1.9.2/install.ps1))) -Version 0.25.0.0
```

[`nova-nix self upgrade`](https://novavero.ai/docs/nova-nix/guides/upgrade)
puts the newest release, or the one you name, in the place of the one you have.
Running the installer again does the same. It is how you upgrade a nova-nix
older than 0.26.0.0, which has no `self` commands, and an install for every user
on Linux and macOS, with `--daemon`.

### Uninstall

#### Windows

Remove nova-nix from Settings, Apps, Installed apps (Apps & features on
Windows 10), from Control Panel's Programs and Features, or by its own command:

```powershell
nova-nix self uninstall
```

It says what it will remove and asks first. It keeps the store in `C:\nix`, so
installing again finds everything you built or downloaded. `--remove-store`
removes the store too. The reference for
[`self uninstall`](https://novavero.ai/docs/nova-nix/cli#self-uninstall) says what goes and what stays.

Where nova-nix does not run, is older than 0.26.0.0, or is gone and left its
store, the installer removes it with the release it downloads:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Uninstall
```

With `-RemoveStore` added, it removes the store too.

#### Linux and macOS

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --uninstall --remove-store
```

Leave out the remove-store flag to keep the store.

#### An install for every user

It is removed with the daemon flag added, and the uninstall flag alone leaves
it:

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --uninstall --daemon
```

The store goes to the user who runs it, or is removed with the remove-store
flag.

On Windows, where the install is listed in Installed apps as
`nova-nix (all users)`, remove it there or by its own command. Windows asks for
administrator rights:

```powershell
nova-nix self uninstall --daemon
```

A nova-nix older than 0.26.0.0 has no `self` commands, and the installer removes
it, with `-Daemon -Uninstall`.

#### What goes with the store

Removing the store also removes your profiles and what nova-nix recorded of its
fetches and downloads. While the store stays, so do they. A profile is removed
only where its links lead into this store, since upstream Nix keeps profiles in
the same places. Any other link is left, and named. On Windows the reference for
[`self uninstall`](https://novavero.ai/docs/nova-nix/cli#self-uninstall) says what becomes of the record
`nova-nix pc` keeps.

The store is removed only once [the ownership check](#the-ownership-check) finds
it yours, and never through a link. On macOS only the volume the installer's own
records name is deleted, never one with the same name it has no record of.

A `result` link that a build left in a folder leads into the store. On Windows
remove it with `cmd /c rmdir result`: Windows PowerShell's `Remove-Item` offers
to delete what the link leads to. Elsewhere, `rm result` removes the link
alone.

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

The archive unpacks to a single directory holding `bin/`, `share/`, on Linux
`libexec/`, and nova-nix's README, license and notices. Only `bin/` goes on
`PATH`.

- `bin/`: the `nova-nix` executable and `nova-nix-sandbox`, the sandbox's
  helper, which nova-nix finds beside itself.
- `share/`: the bundled `<nix/*>` search path, and
  `nova-nix/develop/get-env.sh`. The search path is resolved relative to the
  executable, which is what lets an installed nova-nix build rather than only
  evaluate. `nova-nix develop` and `print-dev-env` run the script to capture a
  derivation's build environment.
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

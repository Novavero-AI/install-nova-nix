# Install nova-nix for every user

`install.sh --daemon` installs nova-nix once for every user of a Linux or macOS
machine. nova-nix's daemon runs as a service of the machine, owns the store and
builds for the other users. Each build runs as one of a set of build users, so
it runs as neither the user who asked for it nor root.

On Windows, `install.ps1 -Daemon` does the same with nova-nix's Windows service,
[below](#on-windows). The sections before it are for Linux and macOS.

## What it needs

- `sudo`. Run the installer as yourself, not with `sudo`: it asks for your
  password when a step needs root.
- nova-nix 0.15.0.0 or newer. An older `--version` is refused.
- `curl`, in `/usr/bin` or `/bin`, since root downloads the release itself. It
  is not needed when you give the release's folder with `--from`.
- On Linux:
  - systemd, which runs the daemon as a service.
  - SELinux not enforcing, since the installer writes no SELinux policy for the
    daemon.
  - The shadow tools (`groupadd`, `useradd`, `usermod`, `userdel` and
    `groupdel`), `getent` and `sha256sum`.
  - `setfacl` and `getfacl`, from the acl package, only when part of `/nix` is
    yours, as a store an install for one user left is, or when an earlier run
    stopped before it finished. The installer finds and clears the ACL entries
    on what it gives to root, and refuses without the two tools.
- On macOS: `dscl` and `dseditgroup`, which macOS ships.

## Install

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --daemon
```

The installer looks at the machine and refuses what that shows before it changes
anything. What you could change until `/nix` is root's, it can only judge once
it is, so it takes `/nix` [first](#what-is-given-to-root).

A refusal after that leaves `/nix` root's, with [its record](#the-store). Run
the installer again to go on from there, or run it with `--uninstall --daemon`
to give `/nix` back.

The README's [table](../../README.md#versions-and-upgrades) describes
`--version` and `--from`, and which flags do not go together.

Open a new shell, and nova-nix is on its `PATH`:

```console
$ nova-nix eval --expr '1 + 2'
3
```

## What it sets up

The installer adds a program, build users, a service and lines that set `PATH`,
and makes the store root's. It writes no `/etc/nix/nix.conf`.

### The program

It is in `/nix/var/nova-nix`, which only root can change. Root fetches the
release and its `SHA256SUMS` into a directory only root can enter, or copies
them from the folder `--from` names, which it trusts. It checks the archive
there before it unpacks it.

### The build users

The group `nixbld` and 32 users in it, each also a member of the group:

| | Linux | macOS |
| --- | --- | --- |
| Group | `nixbld`, gid 30000 | `nixbld`, gid 350 |
| Users | `nixbld1` to `nixbld32` | `_nixbld1` to `_nixbld32` |
| Uids | 30001 to 30032 | 351 to 382 |
| Login | Passwords locked | Hidden from the login window |

An account or a group of these names or numbers that the installer did not make
is refused.

### The store

`/nix/store` is owned by root in the group `nixbld`, which may add to it and
remove only what it added. `/nix`, `/nix/var` and `/nix/var/nix` belong to root.
The daemon listens on `/nix/var/nix/daemon-socket/socket`, which every user can
reach. On macOS `/nix` is the case-sensitive volume the README's
[store section](../../README.md#the-store) describes.

`/nix/.nova-nix-daemon` records that the installer made `/nix` root's, and
whether its install or removal began or finished. Uninstalling removes it.

### The service

It is started now and at boot:

- On Linux it is `/etc/systemd/system/nova-nix-daemon.service`.
- On macOS it is the LaunchDaemon
  `/Library/LaunchDaemons/ai.novavero.nova-nix.daemon.plist`, which writes the
  daemon's standard error to `/var/log/nova-nix-daemon.log`.

### The `PATH` lines

They put the program's `bin/` on every user's `PATH`, and ahead of it each
user's `~/.nix-profile/bin`:

| Where | Files |
| --- | --- |
| Linux | `/etc/profile.d/nova-nix.sh`, and each of `/etc/bash.bashrc`, `/etc/bashrc`, `/etc/zsh/zshrc` and `/etc/zshrc` that exists |
| macOS | `/etc/bashrc` and `/etc/zshrc`, and `/etc/paths.d/nova-nix` for the program's `bin/` as well |
| fish, where it has a system directory | `conf.d/nova-nix.fish` in that directory |

Root writes a file only where it is not a link and no account other than root
can change a directory on the way to it. A package manager's own fish directory,
such as Homebrew's, is its user's, so the installer leaves it and prints the
lines to add by hand. It does the same for a `/etc/paths.d/nova-nix` that holds
anything else.

## What it protects

The installer protects other accounts, the finished install and an interrupted
run:

- Once it has run, everything in `/nix` outside the store, which the daemon
  reads and runs as root, belongs to root and cannot be written by group or
  other.
- [The store](#the-store) belongs to root, and what is in it belongs to root or
  to a build user.
- A run that stopped is finished by [running the installer
  again](#a-run-that-stops).

It does not defend against processes running as the user who runs it, while it
runs. Such a process already controls that user's shell, `PATH` and startup
files, and so what that user's `sudo` runs. Run the installer only where you
trust what runs as your account.

## Coming from an install for one user

The installer refuses while you have an install for one user in `~/.nova-nix`.
Remove that install, which keeps the store, then install for every user:

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --uninstall
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --daemon
```

The second command gives the store, and everything in it that is yours, to root,
so what you built stays.

### What is given to root

The installer takes `/nix`, what the daemon keeps in it and everything else in
`/nix` outside the store for root first:

1. What you own becomes root's.
2. What root owns then loses its write bit for group and other, and its set-id
   bits. A file with more than one name keeps its mode, since it may be a file
   of the system's.
3. The ACL entries of everything it passes are cleared. Those of a file with
   more than one name are too, since an ACL belongs to the file and not to a
   name.

Whatever is in the daemon's socket directory or its pool of build users that
root does not own is removed, whoever owns it, as a socket a daemon of yours
left is.

### What is checked after

Every run checks `/nix` outside the store, once it is root's:

- All of it belongs to root.
- None of it but a link or a socket can be written by group or other.
- No file sets a user or group id.
- Nothing has an ACL entry, which is checked when part of `/nix` was yours or an
  earlier run stopped before it finished.

The first run, which gives the store to root, also checks the store once it is
root's, and so does a run that finishes one that stopped:

- Every entry belongs to root or a build user.
- None outside a build's own directories can be written by everyone or sets a
  user or group id.
- None has an ACL entry.

The installer refuses, and names the entry, when one of these does not hold.

### What is refused

These are refused, and the message names the entry. Remove it, then run the
installer again.

- A store that another account owns, or that upstream Nix manages.
- In `/nix` outside the store, a link, a socket or a pipe of yours, or another
  account's entry.
- A file in `/nix` that sets a user or group id and is not yours.
- A file of root's in `/nix` with more than one name, which the first run
  cannot tell from a hard link to a file of the system's.
- A mount at `/nix` or inside it that another account made or can make: a FUSE
  mount, and on macOS any mount that an account other than root mounted, a disk
  image or a network share among them. It shows what that account chooses, and
  can be detached and attached again.

A separate filesystem that root mounted, for `/nix/store` or `/nix/var`, is
allowed.

A `/nix` that is root's and holds more than an empty directory is refused too,
unless the record, the service, the program or the build users show that this
installer made it root's. The message says what to do about each case.

### A run that stops

A run that stops after `/nix` is recorded is finished by running the installer
again. One that is killed between giving `/nix` to root and writing the record
leaves a root's `/nix` the next run refuses, and the message gives the command
that writes the record.

## Upgrade

Run the install again. It replaces the program and restarts the daemon, which
ends the builds in progress. The accounts, the store and the startup files stay
as they are.

The new daemon must answer a client, and stay up for a few seconds, before the
previous program is removed. If it does not, the install fails. The previous
program and service definition are put back, and started if they were running.

A program in `/nix/var/nova-nix` that the record does not show this installer
installed is replaced, and is not put back, run or started.

The program and the service are left as they are, and the daemon is not
restarted, when the release is the same, the service is as the installer writes
it and the daemon answers. A service that was disabled is enabled again, and one
that was stopped or unloaded is started.

## Check that it runs

On Linux:

```sh
systemctl status nova-nix-daemon
journalctl -u nova-nix-daemon
```

On macOS:

```sh
sudo launchctl print system/ai.novavero.nova-nix.daemon
tail /var/log/nova-nix-daemon.log
```

Any user can then build through the daemon. See
[nova-nix's README](https://github.com/Novavero-AI/nova-nix#readme) for its
commands and settings.

## Change its settings

The daemon reads these files in order, and a later one overrides an earlier one:

1. `/etc/nix/nix.conf`
2. `/etc/xdg/nix/nix.conf`
3. root's own `~/.config/nix/nix.conf`

Create or edit one as root, then restart the daemon. On Linux:

```sh
sudo systemctl restart nova-nix-daemon
```

On macOS:

```sh
sudo launchctl kickstart -k system/ai.novavero.nova-nix.daemon
```

The installer reads these files, and the files that `include` and `!include`
lines name, as the daemon does. It refuses:

- a file that is a link
- a file that an account other than root can change, or that is in a directory
  such an account can change
- a file that is not there, where such an account could make it
- a file that sets `build-users-group` to anything but `nixbld`

## Uninstall

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --uninstall --daemon
```

This removes the service, the program, the startup file lines and the build
users it made, and gives the store to the user who ran it. Add `--remove-store`
to remove the store too, and on macOS its volume. What `/nix` holds outside the
store that the daemon does not keep stays, and is root's.

On a machine with an install for every user, `--uninstall` without `--daemon`
leaves that install in place, and `--remove-store` without `--daemon` is
refused.

With `--daemon` it refuses, and changes nothing:

- where upstream Nix manages `/nix/store`
- where a root-owned `/nix` that holds more than an empty directory shows no
  sign that this installer made it

A run that stops partway, once the record is written, is finished by running it
again.

## On Windows

`install.ps1 -Daemon` installs nova-nix once for every user of a Windows
machine. nova-nix's service owns the store in `C:\nix` and builds for the other
users. Each build runs as one of a set of build accounts, so it runs as neither
the user who asked for it nor SYSTEM.

### What it needs

- An elevated, 64-bit PowerShell, on an administrator's account that is not
  SYSTEM. A 32-bit PowerShell, a PowerShell that is not elevated and SYSTEM are
  each refused.
- Windows 10 version 1809 (build 17763) or Windows Server 2019, or later.
- nova-nix 0.17.0.0 or newer. An older `-Version` is refused. The release's
  Windows archive holds `nova-nix-sandbox.exe` beside `nova-nix.exe`, which the
  service needs.
- A `C:\nix`, if there is one, on NTFS, that holds the directory `store` alone
  and meets the rules below. The installer refuses anything else before it
  changes anything. nova-nix makes a store that is missing.
  - Everything in `C:\nix` must belong to the account that runs the installer,
    SYSTEM, Administrators or the service.
  - No other account may change any of it, except that the groups `nixbld` and
    `nixfod`, and the sandbox their builds run in, may create entries in
    `C:\nix\store`.
  - A `C:\nix` that nova-nix has handed to its service is checked at its two
    directories alone, since the service's builds own what is below them.

nova-nix's reference for
[`daemon install`](https://novavero.ai/docs/nova-nix/cli#daemon-install) lists
what else it refuses.

Developer Mode (Settings, For developers) is not required. Without it the
service still makes the symbolic links a package holds, but the accounts it
builds as cannot, so a build whose own tool makes one fails. The installer warns
when it is off.

The installer turns on Windows' long path setting, without which a build whose
own files have paths of 260 characters or more fails, and says so. The setting is
the whole machine's, so removing nova-nix leaves it on.

### Install

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Daemon
```

The one-line form that pipes the script to `iex` takes no arguments, so this one
passes `-Daemon` to the script block. The README's
[table](../../README.md#versions-and-upgrades) describes `-Version` and `-From`,
and which flags do not go together.

The installer, and then nova-nix run on the unpacked program, refuse what is
wrong before anything changes outside a scratch folder in `C:\Program Files`.
Once the program is in place, an install that stops is finished by running the
installer again, or removed with `-Daemon -Uninstall`.

Open a new terminal, and nova-nix is on its `Path`:

```console
> nova-nix eval --expr '1 + 2'
3
```

### What it sets up

- **The program**, in `C:\Program Files\nova-nix`, owned by Administrators, with
  `uninstall.ps1` beside it. Only administrators can change it, which the
  service requires of the program it runs and of every folder on the way to it.
- **The machine `Path`**: `%USERPROFILE%\.nix-profile\bin`, a reference that
  each user's own profile folder resolves, and then the program's `bin\`.
- **The build accounts**: the local groups `nixbld` and `nixfod`, and the
  accounts in them, `nixbld1` to `nixbld32` for ordinary builds and `nixfod1` to
  `nixfod8` for fixed-output builds. They cannot log on interactively, through
  the network or through Remote Desktop.
- **The store**, `C:\nix\store`, which nova-nix hands to the service. Users can
  read it and add to it through the service, and cannot write it.
- **The service**, `nova-nix`, which runs as `NT SERVICE\nova-nix` and is
  started now. Windows starts it at each boot, after its other automatic
  services, again if it fails, and, while it is stopped, when a user's command
  needs it. Its messages go to the Application event log under the source
  `nova-nix`. It starts a second service, `nova-nix-devices`, which gives builds
  access to the null device and the mount point manager and then stops.
- **`%ProgramData%\nix`**, where the settings the service reads go.
- **An entry in Installed apps**, `nova-nix (all users)`.

### Coming from an install for one user

The installer refuses while you have an install for one user in
`%LOCALAPPDATA%\Programs\nova-nix`. Remove that install, which keeps the store,
then install for every user:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Uninstall
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Daemon
```

The second command hands the store to the service, and what you built stays in
it. The installer refuses to install for one user, to set up a store with
`-StoreOnly` and to remove the store with `-Uninstall -RemoveStore` while the
service has the store.

### Upgrade

Run [`nova-nix upgrade`](https://github.com/Novavero-AI/nova-nix/blob/main/docs/guides/upgrade.md#upgrade-an-install-for-every-user-on-windows)
in an elevated PowerShell, or run the install again. The accounts and the store
stay as they are. The installer:

1. disables the service, so that Windows does not start it meanwhile, and stops
   it, which ends the builds it is running, waiting up to 100 seconds for it
2. puts the new program in its place
3. has nova-nix register the service again
4. starts the service

Where the service has not stopped in that time, the installer fails with the
previous program in place. Run it again once the service has stopped. Where the
program cannot be replaced, the installer says so, leaves the previous program
in place and starts the service again. An installer that is cut short can leave
the service disabled until you run it again.

### Check that it runs

```powershell
Get-Service nova-nix
Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'nova-nix' } -MaxEvents 20
```

Any user can then build through the service, as one of its build accounts.

### Change its settings

The service reads `%ProgramData%\nix\nix.conf` when it starts. Edit it as an
administrator, then run `Restart-Service nova-nix`.

### Uninstall

Each user who used `nova-nix pc` runs `nova-nix pc remove` first, in a PowerShell
that is not elevated. It gives back the settings, variables and `Path` entries of
that user that `pc` changed, which otherwise stay as they are.

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Daemon -Uninstall
```

This stops and removes the services, the build accounts and the program. It
takes the program's `Path` entries out of the machine `Path`, and removes the
entry in Installed apps. That entry's Uninstall does the same, after asking
Windows for administrator rights. `%ProgramData%\nix` stays.

The store goes to the administrator who ran it. `-RemoveStore` removes the store
instead, once [the ownership check](../../README.md#the-ownership-check) finds
it that administrator's. It also removes the profiles and caches nova-nix keeps
for that user, and leaves the record `nova-nix pc` keeps, as the README's
[What goes with the store](../../README.md#what-goes-with-the-store) says.

`-Uninstall` without `-Daemon` leaves an install for every user in place. A run
that stops partway is finished by running it again.

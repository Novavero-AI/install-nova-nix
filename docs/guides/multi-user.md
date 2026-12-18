# Install nova-nix for every user

`install.sh --daemon` installs nova-nix once for every user of a Linux or macOS
machine. nova-nix's daemon runs as a service of the machine, owns the store and
builds for the other users, each build as one of a set of build users, so a
build runs as neither the user who asked for it nor root. Windows installs
nova-nix for the current user only.

## What it needs

- `sudo`. Run the installer as yourself, not with `sudo`: it asks for your
  password when a step needs root.
- nova-nix 0.15.0.0 or newer. An older `--version` is refused.
- Linux: systemd, SELinux not enforcing, and the shadow tools (`groupadd`,
  `useradd`, `usermod`, `userdel` and `groupdel`) and `getent`. The daemon runs
  as a systemd service, and the installer writes no SELinux policy for it.
  `setfacl` and `getfacl`, from the acl package, are needed only when part of
  `/nix` is yours, as a store an install for one user left is, or when an earlier
  run stopped before it finished: the installer finds the ACL entries on what it
  gives to root, clears them, and refuses without the two tools.
- macOS: `dscl` and `dseditgroup`, which macOS ships.

## Install

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --daemon
```

Everything that can refuse does so before the first change. `--version` and
`--from` work as the README's
[table](../../README.md#versions-and-upgrades) describes, and `--daemon` does not
go with `--store-only`.

Open a new shell, and nova-nix is on its `PATH`:

```console
$ nova-nix eval --expr '1 + 2'
3
```

## What it sets up

- **The program**, in `/nix/var/nova-nix`, which only root can change.
- **The build users**: the group `nixbld` and the users in it, 32 of them, each
  also a member of the group. On Linux they are `nixbld1` to `nixbld32`,
  uids 30001 to 30032, in gid 30000, with their passwords locked. On macOS they
  are `_nixbld1` to `_nixbld32`, uids 351 to 382, in gid 350, and hidden from
  the login window. An account or a group of these names or numbers that the
  installer did not make is refused.
- **The store**, `/nix/store`, owned by root in the group `nixbld`, which may
  add to it and remove only what it added. `/nix`, `/nix/var` and
  `/nix/var/nix` belong to root, and the daemon listens on
  `/nix/var/nix/daemon-socket/socket`, which every user can reach. On macOS
  `/nix` is the case-sensitive volume the README's
  [store section](../../README.md#the-store) describes. `/nix/.nova-nix-daemon`
  records that the installer made `/nix` root's, and whether its install or
  removal began or finished; uninstalling removes it.
- **The service**, started now and at boot. On Linux it is
  `/etc/systemd/system/nova-nix-daemon.service`. On macOS it is the
  LaunchDaemon `/Library/LaunchDaemons/ai.novavero.nova-nix.daemon.plist`, which
  writes the daemon's standard error to `/var/log/nova-nix-daemon.log`.
- **`PATH` for every user**: the program's `bin/`, and ahead of it each user's
  `~/.nix-profile/bin`. On Linux the lines go in `/etc/profile.d/nova-nix.sh`
  and in each of `/etc/bash.bashrc`, `/etc/bashrc`, `/etc/zsh/zshrc` and
  `/etc/zshrc` that exists. On macOS they go in `/etc/bashrc` and `/etc/zshrc`,
  and the program's `bin/` is also in `/etc/paths.d/nova-nix`. Where fish has a
  system directory, a `conf.d/nova-nix.fish` goes in it. Root writes a file only
  where it is not a link and no account other than root can change a directory
  on the way to it. A package manager's own fish directory, such as Homebrew's,
  is its user's, so the installer leaves it and prints the lines to add by hand,
  as it does for a `/etc/paths.d/nova-nix` that holds anything else.

The installer writes no `/etc/nix/nix.conf`.

## Coming from an install for one user

An install in `~/.nova-nix` is removed first, keeping the store, and the
installer says so:

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --uninstall
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --daemon
```

The second command gives the store, and everything in it, to root, so what you
built stays, and clears the ACL entries on what it gives. It takes `/nix` and what
the daemon keeps in it for root first, and checks them again once they are root's.
A store that another account owns, or that upstream Nix manages, is refused. So is
a `/nix` that is root's and holds more than an empty directory, unless the record,
the service, the program or the build users show that this installer made it
root's. A run that stops partway is finished by running it again.

## Upgrade

Run the install again. It replaces the program, restarts the daemon, which ends
the builds in progress, and leaves the accounts, the store and the startup files
as they are. The new daemon must answer a client, and stay up for a few seconds,
before the previous program is removed. If it does not, the install fails and the
previous program and service definition are put back, and started if they were
running. A program in `/nix/var/nova-nix` that the record does not show this
installer installed is replaced, and is not put back, run or started.

With the same release, the service as the installer writes it and a daemon that
answers, it leaves the program and the service as they are and does not restart
the daemon. A service that was disabled is enabled again, and one that was
stopped or unloaded is started.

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

The daemon reads `/etc/nix/nix.conf`. Create or edit it as root, then restart the
daemon, with `sudo systemctl restart nova-nix-daemon` on Linux or
`sudo launchctl kickstart -k system/ai.novavero.nova-nix.daemon` on macOS. The
installer refuses a `/etc/nix` or a `nix.conf` that an account other than root can
change, and one that sets `build-users-group` to anything but `nixbld`. It reads
the files that `include` and `!include` lines name as the daemon does, and refuses
one that an account other than root can change.

## Uninstall

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --uninstall --daemon
```

This removes the service, the program, the startup file lines and the build
users it made, and gives the store to the user who ran it. Add `--remove-store`
to remove the store too, and on macOS its volume. `--uninstall` without
`--daemon` leaves an install for every user in place, and `--remove-store`
without `--daemon` is refused on a machine that has one. With `--daemon` it
refuses, and changes nothing, where upstream Nix manages `/nix/store`, and where a
root-owned `/nix` that holds more than an empty directory shows no sign that this
installer made it. A run that stops partway is finished by running it again.

# Install nova-nix for every user

The installers' daemon flag installs nova-nix once for every user of a machine.
nova-nix's daemon, on Windows its service, owns the store and builds for the
other users.

Linux and macOS come first here, then [Windows](#on-windows).

## What it needs

- `sudo`. Run the installer as yourself: nova-nix asks for your password.
- nova-nix 0.27.0.0 or newer. For an older one, see the README's
  [versions](../../README.md#versions-and-upgrades).
- On Linux, systemd.

The reference for [`self install`](https://novavero.ai/docs/nova-nix/cli#self-install)
says what is refused.

## Install

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --daemon
```

nova-nix says what it will do and asks first. Then open a new shell:

```console
$ nova-nix eval --expr '1 + 2'
3
```

## What it sets up

The program goes in `/nix/var/nova-nix`, the store in `/nix/store` goes to the
daemon, and every user gets nova-nix on `PATH`. An install for one user that you
have stays as it is. The reference for
[`self install`](https://novavero.ai/docs/nova-nix/cli#self-install) and
[`daemon install`](https://novavero.ai/docs/nova-nix/cli#daemon-install)
describes each.

## Upgrade

```sh
nova-nix self upgrade
```

[Upgrade nova-nix](https://novavero.ai/docs/nova-nix/guides/upgrade#upgrade-an-install-for-every-user-on-linux-and-macos)
says what happens to the daemon and the builds it is running. Running the
[install](#install) again does the same, and is how you upgrade a nova-nix
0.26.0.0 or older.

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

## Change its settings

The daemon reads `/etc/nix/nix.conf` when it starts. Edit it as root, then
restart the daemon. On Linux:

```sh
sudo systemctl restart nova-nix-daemon
```

On macOS:

```sh
sudo launchctl kickstart -k system/ai.novavero.nova-nix.daemon
```

## Uninstall

```sh
nova-nix self uninstall --daemon
```

The store goes to the user who runs it, and `--remove-store` removes it instead.
The reference for
[`self uninstall`](https://novavero.ai/docs/nova-nix/cli#self-uninstall) says
what goes and what stays.

Where nova-nix does not run, or is 0.26.0.0 or older and so cannot remove the
install itself, the installer removes it with the release it downloads:

```sh
curl --proto '=https' --tlsv1.2 -fsSL https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.sh | sh -s -- --uninstall --daemon
```

## On Windows

`install.ps1 -Daemon` installs nova-nix once for every user of a Windows
machine. nova-nix's service owns the store in `C:\nix` and builds for the other
users. Each build runs as one of a set of build accounts, so it runs as neither
the user who asked for it nor SYSTEM.

### What it needs

- An administrator's account. The service takes administrator rights to set up,
  and Windows asks for them.
- Windows 10 version 1809 (build 17763) or Windows Server 2019, or later.
- nova-nix 0.26.0.0 or newer. For an older one, see the README's
  [versions](../../README.md#versions-and-upgrades).

nova-nix's reference for [`self install`](https://novavero.ai/docs/nova-nix/cli#self-install) and
[`daemon install`](https://novavero.ai/docs/nova-nix/cli#daemon-install) says what is refused.

### Install

In PowerShell:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Daemon
```

The one-line form that pipes the script to `iex` takes no arguments, so this one
passes `-Daemon` to the script block. The README's
[table](../../README.md#versions-and-upgrades) describes the other arguments.

nova-nix says what it will do and asks first. Open a new terminal, and nova-nix
is on its `Path`:

```console
> nova-nix eval --expr '1 + 2'
3
```

### What it sets up

The program goes in `C:\Program Files\nova-nix`, with the service `nova-nix`,
its build accounts and groups, the store in `C:\nix`, two entries in the
machine `Path` and `nova-nix (all users)` in Installed apps. The reference for
[`self install`](https://novavero.ai/docs/nova-nix/cli#self-install) and
[`daemon install`](https://novavero.ai/docs/nova-nix/cli#daemon-install) describes each, and the long path
setting it turns on.

### Coming from an install for one user

The install for every user is refused while you have an install for one user.
Remove that one, which keeps the store, then install for every user:

```powershell
nova-nix self uninstall
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Daemon
```

The second command hands the store to the service, and what you built stays in
it. A nova-nix older than 0.26.0.0 has no `self` commands: remove it with the
installer and `-Uninstall`.

### Upgrade

```powershell
nova-nix self upgrade
```

[Upgrade nova-nix](https://novavero.ai/docs/nova-nix/guides/upgrade#upgrade-an-install-for-every-user-on-windows)
says what happens to the service and the builds it is running. Running the
install again does the same, and is how you upgrade a nova-nix older than
0.26.0.0.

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

```powershell
nova-nix self uninstall --daemon
```

Or remove `nova-nix (all users)` in Installed apps. The store goes to the
administrator who ran it, and `--remove-store` removes it instead. A run that
stops partway is finished by running it again. The reference for
[`self uninstall`](https://novavero.ai/docs/nova-nix/cli#self-uninstall) says what goes and what stays, and what
becomes of the settings `nova-nix pc` holds.

Where nova-nix does not run, or is older than 0.26.0.0 and so has no `self`
commands, the installer removes it with the release it downloads:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/Novavero-AI/install-nova-nix/v1/install.ps1))) -Daemon -Uninstall
```

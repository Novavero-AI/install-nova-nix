# Contributing to install-nova-nix

Bug reports, questions and pull requests are welcome. Use
[GitHub issues](https://github.com/Novavero-AI/install-nova-nix/issues) for
bugs and questions. Planned work is on the
[Nova roadmap](https://github.com/orgs/Novavero-AI/projects/1).

## Reporting a bug

Search the existing issues first. Include:

- your operating system and architecture, and the shell you ran the
  installer in
- the command you ran, or for the action, a link to the workflow run
- the full output, and the nova-nix version it installed or tried to install

## Reporting a security issue

Do not open a public issue for a vulnerability. Report it privately through
[GitHub's vulnerability reporting](https://github.com/Novavero-AI/install-nova-nix/security/advisories/new).

## Submitting a pull request

`install.sh` is POSIX sh, for macOS and Linux. `install.ps1` runs in Windows
PowerShell 5.1 and PowerShell 7. `action.yml` is a composite action that
installs a release on a GitHub Actions runner and sets up its store, with
`install.sh` on macOS and Linux and with the release itself on Windows. The
installers change the machine they run on, so try a change on one you can reset.
The Test workflow runs the installers and the action on Windows, macOS and Linux
for every pull request.

Before you push, check `install.sh` with shellcheck, and what it does itself
with its check, which installs nothing and downloads nothing. It runs with the
shell named, and CI runs it with `sh`, `dash` and `bash`:

```console
$ shellcheck install.sh .github/check-install-sh.sh
$ .github/check-install-sh.sh sh
```

- Keep each pull request to one change.
- Comments say what the code does and why. A reference to another
  project's source, which goes stale as that project changes, belongs in
  the commit message or pull request, not in a comment.
- `install.ps1` must pass PSScriptAnalyzer with the settings of the Lint job
  in [test.yml](.github/workflows/test.yml), which check it against Windows
  PowerShell 5.1 and PowerShell 7.
- Keep files ASCII.
- Pull requests are rebase-merged, so each commit lands on `main` as written.
  Write commit subjects as `Area: summary`, with an area such as `Installer`,
  `Action` or `CI`.

## Documentation

- Docs describe `main` as it is and link to the reference rather than
  repeat it. They carry no history, issue numbers or line numbers.

## AI-assisted contributions

AI-assisted contributions are welcome. You are responsible for everything
you submit, however it was produced.

## License

By contributing, you agree that your contributions are licensed under the
[Apache License 2.0](LICENSE). If you add material copied from another
project, list it in [NOTICE](NOTICE) with its source and license.

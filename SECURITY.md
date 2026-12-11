# Security policy

This repository holds cachy-borg, a program that runs as root on a
workstation: it reads every file it backs up, holds the passphrase and SSH key
of the machine's Borg repository, and creates and deletes Btrfs snapshots. A
weakness in it can expose the backups or their key, or harm the machine's
data.

## Reporting a vulnerability

Please report privately, through GitHub: the repository's **Security** tab,
then **Report a vulnerability**. Do not open a public issue or pull request for
a security problem.

Useful details: the settings or files concerned, what an attacker can do, and
how to reproduce it.

## Scope

- In scope: `cachy-borg`, the systemd units, the `PKGBUILD` and
  `Makefile`, the release workflow and its signing key (`ci/`, `keys/`),
  and the examples and CI in this repository.
- Out of scope: vulnerabilities in Borg, OpenSSH, Python or btrfs-progs
  themselves; report those to their projects.

## The signing key

Workstations install and update cachy-borg as root from this repository's
releases, and trust only packages signed with the key in
`keys/cachy-borg.asc`. Its secret half is a secret of the repository's
`release` environment, which only the release job on main can read. If it
may have leaked, a new key replaces it (AGENTS.md, "Releasing"), and each
workstation removes the old one:

```bash
sudo pacman-key --delete <old fingerprint>
```

# cachy-borg

Hourly Borg backups of a CachyOS workstation. Each run snapshots the Btrfs
subvolumes it backs up, so every file is saved as it was at one moment, and
sends what changed to a Borg repository: a Hetzner Storage Box sub-account,
another SSH server with Borg 1.4, or a local disk. A run missed while the
machine was off or asleep happens when it is back.

It is one Python program (standard library only) and a systemd timer. It
needs CachyOS or Arch Linux, Borg 1.4 (`borg`), Python 3.12 or newer, and
btrfs-progs. AGENTS.md is for changing it.

## What a run does

1. Skips the run on battery or on a metered connection (both settings).
2. Opens the repository. When it cannot be reached (offline, a hotel
   network), the run ends there, quietly.
3. Takes a read-only snapshot of each Btrfs subvolume the paths are on, and
   mounts each path, read-only, at `/run/cachy-borg/root/<path>`: from
   its snapshot, or from the live filesystem when the path is not on Btrfs.
   The mounts exist only inside the run (its own mount namespace), and the
   snapshots sit at the filesystem's top level, outside every mounted
   subvolume: nobody sees either.
4. `borg create` from there. Archives hold the paths as they are on the
   machine (`home/alice/...`) and are named `<hostname>-<local time>`.
5. Deletes the snapshots.
6. `borg prune` (by default: everything from the last day, then the last
   archive of each hour for 48 hours, of each day for 14 days, of each week
   for 8 weeks, of each month for 12 months), `borg compact` once a day, and
   ten minutes of `borg check --repository-only` once a day. Each check goes
   on where the last stopped, so the whole repository is read over time.
7. Records the result and tells you if something needs you
   ([Notifications](#notifications)).

The backup runs at the lowest CPU and disk priority. When the machine shuts
down or sleeps during a run, Borg saves a checkpoint (and saves one every 10
minutes anyway): the next run goes on from there. A first backup that takes
days is fine.

## Installing

From the cachy-borg package repository, so that pacman updates it with the
rest of the system. The repository is the latest release on GitHub: the
package, signed, and pacman's database for it.

1. **The key that signs the packages.** pacman refuses a package that this
   key did not sign; the second command trusts it, by its fingerprint.

   ```bash
   curl -fsSL https://raw.githubusercontent.com/PatrickH298/cachy-borg/main/keys/cachy-borg.asc | sudo pacman-key --add -
   ```

   ```bash
   sudo pacman-key --lsign-key FINGERPRINT-OF-THE-RELEASE-KEY
   ```

2. **The repository.** Add these lines at the end of `/etc/pacman.conf`
   (`sudoedit /etc/pacman.conf`):

   ```ini
   [cachy-borg]
   SigLevel = Required DatabaseRequired
   Server = https://github.com/PatrickH298/cachy-borg/releases/latest/download
   ```

3. **The package**, with a full system update: installing after a bare
   `-Sy` is a partial upgrade, which Arch does not support.

   ```bash
   sudo pacman -Syu cachy-borg
   ```

It does nothing until it is set up: the next section.

Without the repository, build the package from a clone with `makepkg -si`;
it is then updated only when you do that again.

## Updating

`sudo pacman -Syu` (or `paru`, `yay`) updates cachy-borg with the rest of
the system. The next backup runs the new version; one that is running
finishes with the old. The settings, the keys in `/etc/cachy-borg` and the
timer stay as they are. Each release's notes on GitHub say what changed.

To remove it, stop the timer, then the package:

```bash
sudo systemctl disable --now cachy-borg.timer
```

```bash
sudo pacman -R cachy-borg
```

`/etc/cachy-borg`, `/var/lib/cachy-borg` and the Borg repository stay.

## Setting up

The steps for a Hetzner Storage Box. For another server, the differences are
in steps 1, 3 and 4.

1. **A repository for this machine.** In Hetzner's console, add a
   sub-account to the Storage Box for this machine, with SSH support (and
   external reachability if the machine is not at the Storage Box's
   location). One sub-account and one repository per machine: two machines in
   one Borg 1.x repository slow each other down, and each machine prunes only
   its own archives anyway.

2. **The settings.** Copy the example and set `repository.url`, with the
   sub-account's name:

   ```bash
   sudo cp /usr/share/doc/cachy-borg/config.example.toml /etc/cachy-borg/config.toml
   ```

   ```bash
   sudoedit /etc/cachy-borg/config.toml
   ```

   ```toml
   [repository]
   url = "ssh://u123456-sub1@u123456.your-storagebox.de:23/./borg"
   ```

   Every other setting is explained in that file, and its default is fine to
   start with ([Settings](#settings)).

3. **The passphrase, the SSH key and the server's host key.** Take the
   Storage Box's host key fingerprint (`SHA256:...`, ED25519) from Hetzner's
   documentation, and give it to `init`:

   ```bash
   sudo cachy-borg init --host-key SHA256:...
   ```

   It creates a random passphrase (`/etc/cachy-borg/passphrase`) and an
   SSH key (`/etc/cachy-borg/ssh_key`), writes the server's key to
   `/etc/cachy-borg/known_hosts` if its fingerprint matches, prints the
   public key, and stops: the server does not accept the key yet. Without
   `--host-key`, it shows the server's fingerprints and asks.

4. **The public key on the server.** For a Storage Box sub-account, as
   Hetzner's documentation describes (it asks for the sub-account's
   password):

   ```bash
   sudo cat /etc/cachy-borg/ssh_key.pub | ssh -p 23 u123456-sub1@u123456.your-storagebox.de install-ssh-key
   ```

   On your own server, add it to the Borg user's `authorized_keys`, limited
   to Borg: `command="borg serve --restrict-to-path /srv/borg/<machine>",restrict ssh-ed25519 ...`.

5. **The repository.**

   ```bash
   sudo cachy-borg init
   ```

   It creates the repository (encrypted, `repokey-blake2`) and exports its key
   to `/etc/cachy-borg/repository-key.txt`.

6. **Copies of the passphrase and the key**, away from this machine: a
   password manager, a printout. Without both, nobody can read the backups,
   you included. They do not change; this is done once.

   ```bash
   sudo cat /etc/cachy-borg/passphrase /etc/cachy-borg/repository-key.txt
   ```

7. **A look at the plan**: which paths, from which snapshot, and the Borg
   command lines.

   ```bash
   sudo cachy-borg plan
   ```

8. **The timer**, and a first backup now:

   ```bash
   sudo systemctl enable --now cachy-borg.timer
   ```

   ```bash
   sudo systemctl start --no-block cachy-borg.service && journalctl -fu cachy-borg
   ```

### Network

The machine connects out to the server's SSH port (TCP 23 for a Storage Box,
usually 22 elsewhere) and, with `healthchecks_url`, to that host on TCP 443.
Nothing connects in.

### Protecting the backups from this machine

The machine holds the key to its repository, so whoever controls it can
delete its archives. On a Storage Box, turn on automatic snapshots in
Hetzner's console: only the main account manages them, not the machine's
sub-account. On your own server, `borg serve --append-only` in
`authorized_keys` keeps deleted data recoverable; prune then frees no space
until you compact with a key that is not append-only.

## Settings

`/etc/cachy-borg/config.toml`; `config.example.toml` explains each
setting, with its default. An unknown setting is refused, so a typo stops the
runs (with a notification) rather than being ignored. `sudo cachy-borg
plan` shows what the settings give.

**The schedule** is the timer's: hourly, at a minute fixed for each machine
(within ten minutes of the hour). To change it:

```bash
sudo systemctl edit cachy-borg.timer
```

```ini
[Timer]
OnCalendar=
OnCalendar=*:0/30
```

## What is backed up

By default `/etc`, `/home` and `/root` (`backup.paths`), less caches, trash,
KDE's file index, container images, and Steam's game files (its
`compatdata`, which holds many games' saves, stays): `cachy-borg plan`
lists the patterns. A directory holding a `.nobackup` file or a
`CACHEDIR.TAG` is left out.

- **From Btrfs snapshots**, on CachyOS's default layout (`@`, `@home`,
  `@root`, ...). Each subvolume's snapshot is taken moments after the
  previous one, not at the same instant. A database that is being written to
  (a browser's history, for example) is saved as a power cut would leave it,
  which databases recover from.
- **Live** on any other filesystem (ext4, XFS, ZFS, the vfat `/boot`): a file
  that changes while Borg reads it can be saved half old, half new. Borg says
  so in the journal.
- **Not followed**: other filesystems mounted inside a path, and Btrfs
  subvolumes nested inside one (Docker's, systemd's `/var/lib/machines`,
  Snapper's `/.snapshots`). List one in `backup.paths` to back it up. Paths
  may not contain each other.
- `"/"` alone backs up the root subvolume whole: `/usr` and `/var` too.

## Notifications

To everyone logged in, as desktop notifications:

- **Backup failed**, once when the failures start, with the reason.
- **No backup for N days**, when the last backup is older than
  `alert_after_hours` (48 by default), once a day. Skipped runs (battery,
  metered, offline) say nothing until then.
- **Backups work again**, after either.

With `healthchecks_url` set, each run pings healthchecks.io: success after a
backup, `/fail` after a failed run, `/log` after a skipped one. Give the check
a period of one hour and the grace you can live with; it then also tells you
when the machine stopped running backups altogether.

## Checking on it

```bash
sudo cachy-borg status
```

```bash
journalctl -u cachy-borg
```

```bash
systemctl list-timers cachy-borg.timer
```

`status` shows the last backup, the last run's result, and since when runs
fail, if they do. `sudo cachy-borg run --force` makes a backup now, from
the terminal, even on battery.

## Restoring

`sudo cachy-borg borg ...` is Borg with this machine's repository
settings: `::archive` names an archive, and the repository can be left out.

```bash
sudo cachy-borg borg list
```

One file or directory, into the current directory (owners and permissions
included):

```bash
sudo cachy-borg borg extract ::myhost-2026-12-05T14:07:31 home/alice/Documents/letter.odt
```

To browse an archive, mount it (this needs `python-pyfuse3`), and unmount it
when done: a mount holds the repository's lock, so the hourly runs wait for
it and then fail.

```bash
sudo mkdir -p /mnt/borg && sudo cachy-borg borg mount ::myhost-2026-12-05T14:07:31 /mnt/borg
```

```bash
sudo cachy-borg borg umount /mnt/borg
```

### On a new machine, or after losing the disk

1. Install cachy-borg ([Installing](#installing)), and write
   `/etc/cachy-borg/config.toml` with the same `repository.url` (and the
   old `archive_prefix`, if it set one).
2. Put the passphrase back in `/etc/cachy-borg/passphrase`, mode 600.
3. `sudo cachy-borg init`, install the new SSH key on the server (step 4
   above), and `init` again: it says the repository opens. If the
   repository's own copy of its key is damaged, `sudo cachy-borg borg key
   import` restores it from `repository-key.txt`.
4. Extract what you need, then enable the timer.

## Files

| Path | What |
| --- | --- |
| `/etc/cachy-borg/config.toml` | The settings |
| `/etc/cachy-borg/passphrase`, `ssh_key`, `known_hosts`, `repository-key.txt` | Made by `init`; root only |
| `/var/lib/cachy-borg/state.json` | The last runs' results |
| `/var/lib/cachy-borg/borg` | Borg's security data for the repository |
| `/var/cache/cachy-borg/borg` | Borg's cache (rebuilt if deleted) |
| `/run/cachy-borg` | During a run: the lock, and the mounts (in the run's namespace only) |
| `.cachy-borg/` at each Btrfs filesystem's top level (subvolume id 5) | During a run: the snapshots. A run that was killed leaves them; the next run deletes them |

## Borg 2

cachy-borg uses Borg 1.4's command line and repository format. If an
update brings Borg 2, the runs fail and say so; Borg 2 cannot read a 1.x
repository without a transfer, which this program does not do.

## Development

```bash
python3 -m unittest discover -s tests -p 'test_*.py'
```

```bash
tests/e2e.sh
```

The second builds the package repository a release publishes, in a CachyOS
container running systemd, installs and updates from it, and backs up a
Btrfs filesystem on a loop device to an SSH Borg server in the same
container: it needs Docker and a privileged container. AGENTS.md has the
rest, releases included.

## License

AGPL-3.0 (LICENSE).

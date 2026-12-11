# AGENTS.md

Guidance for coding agents (and people) changing this repository. `CLAUDE.md`
is a link to this file. README.md is the user's guide: what the program does
and how to set it up. Read it before changing anything.

## What this is

`cachy-borg`, one Python program (standard library only, Python 3.12+),
and a systemd service and timer that run it hourly as root on a CachyOS
workstation. Each run snapshots the Btrfs subvolumes it backs up, runs
`borg create` from the snapshots, deletes them, then prunes and maintains the
repository. The package is built with `makepkg` from `PKGBUILD`, which runs
`make install` (`Makefile`).

| Path | What |
| --- | --- |
| `cachy-borg` | The program: settings, the plan, snapshots and mounts, Borg, notifications, the commands |
| `config.example.toml` | Every setting, explained, with its default |
| `systemd/` | The service (`@bindir@` is filled in by `make install`) and the timer |
| `PKGBUILD`, `Makefile` | The package |
| `tests/test_units.py` | Unit tests: no root, no Borg |
| `tests/e2e.sh`, `tests/e2e-container.sh`, `tests/Dockerfile` | The end-to-end test, in a CachyOS container running systemd |

## Rules that protect the user's data

- **This repository is public.** No secrets, no real repository URLs,
  hostnames or fingerprints of the user's machines. Examples use
  `u123456.your-storagebox.de` and `alice`.
- **Nothing outside the program's own snapshots is ever deleted.** The only
  deletion is `btrfs subvolume delete` of a read-only subvolume inside
  `.cachy-borg/` at a Btrfs filesystem's top level (`Workspace`). Never
  `rm -r`, `shutil.rmtree` or any recursive delete under `/run/cachy-borg`:
  live directories are bind-mounted there. Never `borg delete`, never
  `borg check --repair`, never `borg prune` without `--glob-archives` limited
  to the machine's prefix.
- **Mounts stay private.** `run` makes its own mount namespace
  (`private_mounts`) before mounting anything, and the service has
  `PrivateMounts=yes` too. Every mount is read-only.
- **Cleanup always runs.** The signal handler only records the signal;
  nothing raises inside the cleanup. A new step that mounts or snapshots
  something undoes it in `Workspace._cleanup`, and a step that a stop should
  end calls `check_stop()` after it.
- **Secrets stay out of output and other users' reach.** The passphrase goes
  to Borg through `BORG_PASSCOMMAND`, never on a command line or in the
  journal. The healthchecks URL is never logged whole (only its host). Files
  the program writes are created under umask 077.
- **The workstation comes first.** The service runs at the lowest CPU and
  I/O priority, skips on battery and metered connections, and a stop
  (`KillSignal=SIGINT`) makes Borg checkpoint and the program clean up well
  within `TimeoutStopSec`.
- **Quiet unless it needs the user.** Offline and skipped runs notify nobody;
  a failure notifies once when it starts, staleness once a day, recovery
  once (`decide`). Keep it that way: an alert that fires hourly gets ignored.

## Conventions

- **Settings** are strict: an unknown key is an error (`parse_config`). A
  new setting goes in `SCHEMA`, `Config`, `validate` if it has rules, and
  `config.example.toml` as `# key = default` with an explanation (a unit test
  checks the example lists every setting and that its defaults are the
  program's), and README.md if users need to know.
- **Borg 1.4** with `BORG_EXIT_CODES=modern`: rc 1 and 100-127 are warnings,
  80, 81 and 87 a lost connection (treated as offline, not as a failure).
  Borg's arguments are built by `create_args` and `prune_args`; Borg always
  runs from `/run/cachy-borg/root` with relative paths, so archives hold
  `home/...` and the files cache sees the same path every run.
- **Commands** are argument lists, never a shell string. `run()` for short
  ones; `borg()` for Borg, which streams its stderr to the journal.
- **Logs**: `log`, `warn`, `error`; under systemd they carry journald
  priorities. Messages are sentences a user understands without the code.
- **Comments say why**, not what the next line does.
- **Docs**: short sentences, plain words, specifics over adjectives. Change
  README.md and `config.example.toml` in the same commit as the behaviour.
- **Version**: `__version__` in `cachy-borg` and `pkgver` in `PKGBUILD`
  change together (a unit test checks).

## Checking a change

CI (`.github/workflows/ci.yml`) runs these as the required checks `Lint`,
`Unit tests` and `End to end` (`.github/rulesets/main.json`); keep those job
names. Lint, with the pinned tools:

```bash
python3 -m venv /tmp/lint && /tmp/lint/bin/pip install --require-hashes -r ci/requirements.txt
```

```bash
PATH=/tmp/lint/bin:$PATH sh -c 'yamllint --strict . && shellcheck tests/*.sh && actionlint && zizmor --persona regular .github/workflows'
```

```bash
python3 -m unittest discover -s tests -p 'test_*.py'
```

```bash
tests/e2e.sh
```

- The end-to-end test needs Docker, a kernel with Btrfs and loop devices,
  and a privileged container. It builds and installs the package with
  `makepkg` and `pacman -U`, then runs the service against a Btrfs
  filesystem on a loop device and an SSH Borg server in the same container.
  `KEEP=1` leaves the container running. Behind a TLS-inspecting proxy, set
  `TEST_PROXY_PORT` and `TEST_EXTRA_CA`.
- A change in behaviour gets a scenario in `tests/e2e-container.sh`, or a
  unit test when it needs no root and no Borg.
- CI also runs weekly against the current CachyOS image, so an update of
  Borg, Python or systemd that breaks the backups shows up before a user's
  notification does.

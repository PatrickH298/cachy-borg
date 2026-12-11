"""Unit tests for cachy-borg: settings, the plan, Borg's arguments and
exit codes, when to skip, what to tell the user, and the package.
Run with: python3 -m unittest discover -s tests -p 'test_*.py'
"""

import base64
import datetime
import hashlib
import importlib.machinery
import importlib.util
import os
import re
import stat
import tempfile
import tomllib
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent


def load():
    loader = importlib.machinery.SourceFileLoader("cachy_borg", str(REPO / "cachy-borg"))
    spec = importlib.util.spec_from_loader("cachy_borg", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


cb = load()

REPO_URL = "ssh://u1-sub1@u1.your-storagebox.de:23/./borg"


def config(**sections):
    data = {"repository": {"url": REPO_URL}}
    for section, values in sections.items():
        data.setdefault(section, {}).update(values)
    return cb.parse_config(data)


class Settings(unittest.TestCase):
    def test_defaults(self):
        c = config()
        self.assertEqual(c.paths, ["/etc", "/home", "/root"])
        self.assertEqual(c.archive_prefix, cb.default_prefix())
        self.assertEqual(c.excludes(), cb.DEFAULT_EXCLUDE)
        self.assertTrue(c.snapshots and c.skip_on_battery and c.desktop)

    def test_example_file_parses_and_documents_every_setting(self):
        text = (REPO / "config.example.toml").read_text()
        c = cb.parse_config(tomllib.loads(text))
        self.assertTrue(c.repository.startswith("ssh://"))
        for section, keys in cb.SCHEMA.items():
            self.assertIn(f"[{section}]", text)
            for key in keys:
                if key != "url":
                    self.assertIn(f"# {key} =", text, f"{section}.{key} is not in config.example.toml")
        # Uncommenting each default must give the same settings.
        uncommented = re.sub(r"^# ([a-z_]+ = [^<]*)$", r"\1", text, flags=re.MULTILINE)
        self.assertNotEqual(uncommented, text)
        self.assertEqual(cb.parse_config(tomllib.loads(uncommented)), c)

    def test_unknown_keys_and_sections_are_refused(self):
        for data in (
            {"repository": {"url": REPO_URL, "urll": "x"}},
            {"repository": {"url": REPO_URL}, "backups": {}},
            {"repository": {"url": REPO_URL}, "backup": {"path": ["/home"]}},
        ):
            with self.assertRaises(cb.ConfigError):
                cb.parse_config(data)

    def test_types(self):
        for section, values in (
            ("backup", {"snapshots": "yes"}),
            ("backup", {"paths": "/home"}),
            ("backup", {"paths": ["/home", ""]}),
            ("backup", {"upload_limit_kib": True}),
            ("backup", {"upload_limit_kib": -1}),
            ("retention", {"keep_daily": 1.5}),
            ("repository", {"ssh_key": "relative/key"}),
        ):
            with self.assertRaises(cb.ConfigError, msg=values):
                config(**{section: values})

    def test_repository_is_required(self):
        with self.assertRaisesRegex(cb.ConfigError, "repository.url"):
            cb.parse_config({"backup": {}})

    def test_paths(self):
        config(backup={"paths": ["/"]})
        config(backup={"paths": ["/home/alice", "/home/bob", "/srv"]})
        for paths in (
            [],
            ["home"],
            ["/home/"],
            ["/home/../etc"],
            ["//home"],
            ["/home", "/home"],
            ["/home", "/home/alice"],
            ["/", "/etc"],
        ):
            with self.assertRaises(cb.ConfigError, msg=paths):
                config(backup={"paths": paths})
        # A shared prefix is not containment.
        config(backup={"paths": ["/home", "/homework"]})

    def test_values(self):
        for section, values in (
            ("backup", {"archive_prefix": "my host"}),
            ("backup", {"archive_prefix": "a*"}),
            ("backup", {"compression": "zstd; rm"}),
            ("retention", {"keep_within": "2 days"}),
            ("retention", {"keep_within": "0d"}),
            ("retention", {"keep_within": "", "keep_hourly": 0, "keep_daily": 0, "keep_weekly": 0, "keep_monthly": 0}),
            ("maintenance", {"compact_interval_hours": 0}),
            ("maintenance", {"check_max_minutes": 0}),
            ("notify", {"alert_after_hours": 0}),
            ("notify", {"healthchecks_url": "hc-ping.com/abc"}),
            ("repository", {"remote_path": "borg --debug"}),
            ("repository", {"known_hosts": "/etc/my keys/known_hosts"}),
        ):
            with self.assertRaises(cb.ConfigError, msg=values):
                config(**{section: values})
        config(maintenance={"check_interval_hours": 0, "check_max_minutes": 0})
        config(retention={"keep_within": "", "keep_daily": 7})
        config(retention={"keep_within": "36H"})

    def test_excludes_add_to_the_defaults_unless_turned_off(self):
        self.assertEqual(config(backup={"exclude": ["sh:x"]}).excludes(), cb.DEFAULT_EXCLUDE + ["sh:x"])
        self.assertEqual(config(backup={"exclude": ["sh:x"], "default_exclude": False}).excludes(), ["sh:x"])

    def test_load_config_names_the_file(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "config.toml"
            with self.assertRaisesRegex(cb.ConfigError, "does not exist"):
                cb.load_config(path)
            path.write_text("[repository\n")
            with self.assertRaisesRegex(cb.ConfigError, str(path)):
                cb.load_config(path)


class Remote(unittest.TestCase):
    def test_forms(self):
        self.assertEqual(cb.parse_remote(REPO_URL), cb.Remote("u1.your-storagebox.de", 23))
        self.assertEqual(cb.parse_remote("ssh://host/./repo"), cb.Remote("host", 22))
        self.assertEqual(cb.parse_remote("ssh://user@[2001:db8::1]:2222/repo"), cb.Remote("2001:db8::1", 2222))
        self.assertEqual(cb.parse_remote("user@host:repo"), cb.Remote("host", 22))
        self.assertIsNone(cb.parse_remote("/mnt/disk/borg"))
        with self.assertRaises(cb.ConfigError):
            cb.parse_remote("ssh://host:port/repo")


MOUNTINFO = """\
23 1 0:26 /@ / rw,noatime shared:1 - btrfs /dev/mapper/luks-abc rw,compress=zstd:1,subvolid=256,subvol=/@
24 23 0:26 /@home /home rw,noatime shared:2 - btrfs /dev/mapper/luks-abc rw,compress=zstd:1,subvolid=257,subvol=/@home
25 23 0:26 /@root /root rw,noatime shared:3 - btrfs /dev/mapper/luks-abc rw,subvolid=258,subvol=/@root
26 23 259:1 / /boot rw,relatime shared:4 - vfat /dev/nvme0n1p1 rw,fmask=0077
27 23 0:30 / /mnt/my\\040disk rw shared:5 - ext4 /dev/sdb1 rw
28 23 0:26 /@home/alice/share /srv/share rw shared:6 - btrfs /dev/mapper/luks-abc rw,subvolid=257,subvol=/@home
29 23 0:31 / /run rw,nosuid shared:7 - tmpfs tmpfs rw
"""


class FakeStat:
    """lstat for a fake tree: device per subvolume, inode 256 at each root."""

    def __init__(self, entries):
        self.entries = entries  # path -> (dev, ino, kind)

    def __call__(self, path):
        if path not in self.entries:
            raise FileNotFoundError(path)
        dev, ino, kind = self.entries[path]
        mode = {"dir": stat.S_IFDIR, "link": stat.S_IFLNK, "file": stat.S_IFREG}[kind] | 0o755
        return os.stat_result((mode, ino, dev, 1, 0, 0, 0, 0, 0, 0))


TREE = FakeStat(
    {
        "/": (1, 256, "dir"),
        "/etc": (1, 1000, "dir"),
        "/etc/ssh": (1, 1001, "dir"),
        "/home": (2, 256, "dir"),
        "/home/alice": (2, 300, "dir"),
        "/home/alice/vm": (5, 256, "dir"),  # a nested subvolume
        "/home/alice/.hidden": (2, 301, "dir"),
        "/root": (3, 256, "dir"),
        "/boot": (4, 1, "dir"),
        "/mnt": (1, 1002, "dir"),
        "/mnt/my disk": (6, 2, "dir"),
        "/srv": (1, 1003, "dir"),
        "/srv/share": (2, 400, "dir"),  # a bind mount from inside @home
        "/link": (1, 1004, "link"),
        "/file": (1, 1005, "file"),
    }
)


class Plan(unittest.TestCase):
    def setUp(self):
        self.mounts = cb.parse_mountinfo(MOUNTINFO)

    def test_mountinfo(self):
        self.assertEqual(len(self.mounts), 7)
        self.assertEqual(self.mounts[0], cb.Mount("/", "/@", "btrfs", "/dev/mapper/luks-abc", "rw,compress=zstd:1,subvolid=256,subvol=/@"))
        self.assertEqual(self.mounts[4].mountpoint, "/mnt/my disk")

    def test_find_mount(self):
        self.assertEqual(cb.find_mount("/etc/ssh", self.mounts).mountpoint, "/")
        self.assertEqual(cb.find_mount("/home/alice", self.mounts).mountpoint, "/home")
        self.assertEqual(cb.find_mount("/homework", self.mounts).mountpoint, "/")
        self.assertEqual(cb.find_mount("/mnt/my disk/x", self.mounts).fstype, "ext4")
        # The later of two mounts at one place hides the earlier.
        stacked = self.mounts + cb.parse_mountinfo("40 23 0:40 / /boot rw - tmpfs tmpfs rw\n")
        self.assertEqual(cb.find_mount("/boot", stacked).fstype, "tmpfs")

    def plan(self, paths, snapshots=True):
        return {s.path: s for s in cb.plan_sources(paths, self.mounts, snapshots, lstat=TREE)}

    def test_btrfs_paths_come_from_their_subvolume(self):
        plan = self.plan(["/etc/ssh", "/home", "/root", "/home/alice/vm", "/home/alice/.hidden"])
        self.assertEqual((plan["/etc/ssh"].kind, plan["/etc/ssh"].subvolume, plan["/etc/ssh"].relative), ("snapshot", "/", "etc/ssh"))
        self.assertEqual((plan["/home"].subvolume, plan["/home"].relative), ("/home", ""))
        self.assertEqual(plan["/root"].subvolume, "/root")
        self.assertEqual((plan["/home/alice/vm"].subvolume, plan["/home/alice/vm"].relative), ("/home/alice/vm", ""))
        self.assertEqual(plan["/home/alice/.hidden"].relative, "alice/.hidden")
        self.assertIn("snapshot of Btrfs subvolume /home", plan["/home"].describe())

    def test_other_paths_are_read_live(self):
        plan = self.plan(["/boot", "/mnt/my disk", "/srv/share"])
        self.assertEqual(plan["/boot"].kind, "live")
        self.assertIn("vfat", plan["/boot"].reason)
        self.assertEqual(plan["/mnt/my disk"].kind, "live")
        # A bind mount from inside a subvolume: the subvolume's root is not here.
        self.assertEqual(plan["/srv/share"].kind, "live")
        self.assertTrue(all(s.kind == "live" for s in self.plan(["/home", "/etc"], snapshots=False).values()))

    def test_bad_paths_fail(self):
        for path, message in (("/missing", "does not exist"), ("/link", "symbolic link"), ("/file", "not a directory")):
            with self.assertRaisesRegex(cb.Failure, message):
                self.plan([path])

    def test_archive_paths(self):
        self.assertEqual(cb.archive_path("/"), ".")
        self.assertEqual(cb.archive_path("/home/alice"), "home/alice")


class Borg(unittest.TestCase):
    def test_classify(self):
        self.assertEqual(cb.classify(0), "ok")
        for rc in (1, 100, 107, 127):
            self.assertEqual(cb.classify(rc), "warning")
        for rc in (80, 81, 87):
            self.assertEqual(cb.classify(rc), "offline")
        for rc in (2, 13, 52, 73, 90, 128, -2):
            self.assertEqual(cb.classify(rc), "error")

    def test_create_args(self):
        c = config(backup={"paths": ["/", ], "exclude": ["sh:x"], "upload_limit_kib": 500, "archive_prefix": "ws"})
        args = cb.create_args(c, "ws-2026-01-01T00:00:00")
        self.assertEqual(args[0], "create")
        for flag in ("--one-file-system", "--exclude-caches", "--stats"):
            self.assertIn(flag, args)
        self.assertEqual(args[args.index("--exclude-if-present") + 1], ".nobackup")
        self.assertEqual(args[args.index("--upload-ratelimit") + 1], "500")
        self.assertEqual(args[-2:], ["::ws-2026-01-01T00:00:00", "."])
        excludes = [args[i + 1] for i, a in enumerate(args) if a == "--exclude"]
        self.assertEqual(excludes, cb.DEFAULT_EXCLUDE + ["sh:x"])
        self.assertNotIn("--upload-ratelimit", cb.create_args(config(), "x"))
        self.assertEqual(cb.create_args(config(), "x")[-3:], ["etc", "home", "root"])

    def test_prune_args(self):
        args = cb.prune_args(config(backup={"archive_prefix": "ws"}, retention={"keep_monthly": 0}))
        self.assertEqual(args[args.index("--glob-archives") + 1], "ws-*")
        self.assertEqual(args[args.index("--keep-within") + 1], "1d")
        self.assertEqual(args[args.index("--keep-hourly") + 1], "48")
        self.assertNotIn("--keep-monthly", args)
        self.assertNotIn("--keep-yearly", args)
        self.assertNotIn("--keep-within", cb.prune_args(config(retention={"keep_within": ""})))

    def test_env(self):
        os.environ["BORG_PASSPHRASE"] = "from-the-caller"
        try:
            env = cb.borg_env(config(repository={"remote_path": "borg-1.4"}))
        finally:
            del os.environ["BORG_PASSPHRASE"]
        self.assertNotIn("BORG_PASSPHRASE", env)
        self.assertEqual(env["BORG_REPO"], REPO_URL)
        self.assertEqual(env["BORG_PASSCOMMAND"], "cat /etc/cachy-borg/passphrase")
        self.assertEqual(env["BORG_EXIT_CODES"], "modern")
        self.assertEqual(env["BORG_REMOTE_PATH"], "borg-1.4")
        for option in ("StrictHostKeyChecking=yes", "BatchMode=yes", "UserKnownHostsFile=/etc/cachy-borg/known_hosts"):
            self.assertIn(option, env["BORG_RSH"])
        self.assertIn("-i /etc/cachy-borg/ssh_key", env["BORG_RSH"])
        spaced = cb.borg_env(config(repository={"ssh_key": "/etc/my keys/k"}))
        self.assertIn("'/etc/my keys/k'", spaced["BORG_RSH"])


class Conditions(unittest.TestCase):
    def supplies(self, d, **supplies):
        for name, files in supplies.items():
            (Path(d) / name).mkdir()
            for key, value in files.items():
                (Path(d) / name / key).write_text(value + "\n")
        return Path(d)

    def test_battery(self):
        cases = [
            ({}, False),  # a desktop
            ({"BAT0": {"type": "Battery", "status": "Discharging", "scope": "System"}, "AC": {"type": "Mains", "online": "0"}}, True),
            ({"BAT0": {"type": "Battery", "status": "Discharging"}}, True),
            ({"BAT0": {"type": "Battery", "status": "Charging"}, "AC": {"type": "Mains", "online": "1"}}, False),
            ({"BAT0": {"type": "Battery", "status": "Not charging"}, "AC": {"type": "Mains", "online": "1"}}, False),
            # Under heavy load a laptop on its charger can discharge.
            ({"BAT0": {"type": "Battery", "status": "Discharging"}, "ucsi": {"type": "USB", "online": "1"}}, False),
            # A wireless mouse's battery.
            ({"hidpp_battery_0": {"type": "Battery", "status": "Discharging", "scope": "Device"}}, False),
        ]
        for supplies, expected in cases:
            with tempfile.TemporaryDirectory() as d:
                self.assertEqual(cb.on_battery(self.supplies(d, **supplies)), expected, supplies)
        self.assertFalse(cb.on_battery(Path("/nonexistent")))

    def test_metered(self):
        self.assertTrue(cb.parse_metered("u 1\n"))
        self.assertTrue(cb.parse_metered("u 3\n"))
        for output in ("u 0\n", "u 2\n", "u 4\n", "", "garbage"):
            self.assertFalse(cb.parse_metered(output))


T0 = datetime.datetime(2026, 12, 1, 12, 0, tzinfo=datetime.UTC)


def at(hours):
    return T0 + datetime.timedelta(hours=hours)


class Notifications(unittest.TestCase):
    def run_outcomes(self, steps, alert_after=48):
        state, told = {}, []
        for hours, result in steps:
            outcome = cb.Outcome(result, "because", "ws-x" if result == "ok" else "")
            notices = cb.decide(state, outcome, at(hours), alert_after)
            if result == "ok":
                state["last_success"] = cb.iso(at(hours))
            told += [(hours, n.summary) for n in notices]
        return told, state

    def test_success_tells_nothing(self):
        told, state = self.run_outcomes([(0, "ok"), (1, "ok")])
        self.assertEqual(told, [])
        self.assertFalse(state["failure_notified"])

    def test_a_failure_is_told_once_then_recovery(self):
        told, state = self.run_outcomes([(0, "ok"), (1, "failed"), (2, "failed"), (3, "failed"), (4, "ok")])
        self.assertEqual(told, [(1, "Backup failed"), (4, "Backups work again")])
        self.assertIsNone(state["failing_since"])

    def test_skips_tell_nothing_until_stale_then_daily(self):
        steps = [(0, "ok")] + [(h, "skipped") for h in range(1, 100)]
        told, _ = self.run_outcomes(steps)
        self.assertEqual(told, [(48, "No backup for 2 days"), (72, "No backup for 3 days"), (96, "No backup for 4 days")])

    def test_stale_while_failing(self):
        steps = [(0, "ok"), (1, "failed")] + [(h, "failed") for h in range(2, 50)] + [(50, "ok")]
        told, _ = self.run_outcomes(steps)
        self.assertEqual(told, [(1, "Backup failed"), (48, "No backup for 2 days"), (50, "Backups work again")])

    def test_never_succeeded(self):
        told, _ = self.run_outcomes([(h, "skipped") for h in range(0, 49)])
        self.assertEqual(told, [(48, "No backup yet")])

    def test_interrupted_is_not_a_failure(self):
        told, state = self.run_outcomes([(0, "ok"), (1, "interrupted"), (2, "ok")])
        self.assertEqual(told, [])
        self.assertFalse(state.get("failing_since"))

    def test_failure_body_says_when_the_last_backup_was(self):
        state = {"first_run": cb.iso(T0), "last_success": cb.iso(T0)}
        notices = cb.decide(state, cb.Outcome("failed", "borg create failed: x"), at(5), 48)
        self.assertIn("borg create failed: x", notices[0].body)
        self.assertIn("5 hours ago", notices[0].body)
        self.assertTrue(notices[0].critical)

    def test_desktop_sessions(self):
        with tempfile.TemporaryDirectory() as d:
            uid = os.getuid() if os.getuid() >= 1000 else None
            for name in ("0", "999", "abc", "1000000"):
                (Path(d) / name).mkdir()
                (Path(d) / name / "bus").touch()
            if uid:
                (Path(d) / str(uid)).mkdir()
                (Path(d) / str(uid) / "bus").touch()
            sessions = cb.desktop_sessions(Path(d))
            # Root, system users, non-numbers and unknown uids are skipped.
            self.assertEqual([path.name for _, path in sessions], [str(uid)] if uid else [])


class Times(unittest.TestCase):
    def test_age(self):
        self.assertEqual(cb.age(datetime.timedelta(minutes=30)), "less than an hour")
        self.assertEqual(cb.age(datetime.timedelta(hours=1)), "1 hour")
        self.assertEqual(cb.age(datetime.timedelta(hours=47)), "47 hours")
        self.assertEqual(cb.age(datetime.timedelta(hours=49)), "2 days")

    def test_due(self):
        state = {"last_compact": cb.iso(T0)}
        self.assertFalse(cb.due(state, "last_compact", 24, at(23)))
        self.assertTrue(cb.due(state, "last_compact", 24, at(24)))
        self.assertTrue(cb.due({}, "last_compact", 24, T0))


def pgp_fingerprint(armored):
    """The fingerprint of the OpenPGP v4 public key in an armored block,
    as gpg shows it (RFC 4880, 12.2)."""
    lines = armored.strip().splitlines()
    body = lines[lines.index("-----BEGIN PGP PUBLIC KEY BLOCK-----") + 1 : lines.index("-----END PGP PUBLIC KEY BLOCK-----")]
    body = body[body.index("") + 1 :]  # after the armor's headers
    data = base64.b64decode("".join(line for line in body if not line.startswith("=")))
    if data[0] & 0x40:  # a new-format packet header
        tag, first = data[0] & 0x3F, data[1]
        if first < 192:
            length, start = first, 2
        elif first < 224:
            length, start = ((first - 192) << 8) + data[2] + 192, 3
        else:
            length, start = int.from_bytes(data[2:6], "big"), 6
    else:
        tag, size = (data[0] >> 2) & 0x0F, 1 << (data[0] & 3)
        length, start = int.from_bytes(data[1 : 1 + size], "big"), 1 + size
    packet = data[start : start + length]
    if tag != 6 or packet[0] != 4:
        raise ValueError(f"not a v4 public key: packet {tag}, version {packet[0]}")
    return hashlib.sha1(b"\x99" + len(packet).to_bytes(2, "big") + packet).hexdigest().upper()


class Packaging(unittest.TestCase):
    def test_pkgbuild_version_matches(self):
        pkgbuild = (REPO / "PKGBUILD").read_text()
        self.assertIn(f"pkgver={cb.__version__}\n", pkgbuild)

    def test_releases_are_tagged_by_pkgver(self):
        # ci/release.sh tags v<pkgver>: a second pkgrel would never be released.
        pkgbuild = (REPO / "PKGBUILD").read_text()
        self.assertIn("\npkgrel=1\n", pkgbuild)
        self.assertRegex(cb.__version__, r"^\d+\.\d+\.\d+$")

    def test_readme_adds_the_releases_with_signatures_required(self):
        readme = (REPO / "README.md").read_text()
        section = re.search(r"^ *\[cachy-borg\]\n *SigLevel = (.*)\n *Server = (.*)$", readme, re.M)
        self.assertIsNotNone(section, "README.md has no [cachy-borg] section for pacman.conf")
        self.assertEqual(section.group(1), "Required DatabaseRequired")
        self.assertEqual(section.group(2), "https://github.com/PatrickH298/cachy-borg/releases/latest/download")

    def test_readme_trusts_the_key_in_keys(self):
        key = REPO / "keys/cachy-borg.asc"
        self.assertTrue(key.exists(), "keys/cachy-borg.asc is missing: ci/new-signing-key.sh makes it (AGENTS.md, Releasing)")
        trusted = re.search(r"^ *sudo pacman-key --lsign-key (\S+)$", (REPO / "README.md").read_text(), re.M)
        self.assertIsNotNone(trusted, "README.md has no pacman-key --lsign-key command")
        self.assertEqual(trusted.group(1), pgp_fingerprint(key.read_text()))

    def test_units_name_the_config_and_directories_the_program_uses(self):
        service = (REPO / "systemd/cachy-borg.service").read_text()
        self.assertIn("ExecStart=@bindir@/cachy-borg run", service)
        self.assertIn(f"ConditionPathExists={cb.CONFIG_FILE}", service)
        self.assertIn(f"StateDirectory={cb.STATE_DIR.name}", service)
        self.assertIn(f"CacheDirectory={cb.CACHE_DIR.name}", service)
        # systemd would delete a RuntimeDirectory under a run started by hand.
        self.assertNotIn("RuntimeDirectory", service)


if __name__ == "__main__":
    unittest.main()

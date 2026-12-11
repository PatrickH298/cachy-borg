#!/usr/bin/env bash
# The end-to-end test's scenarios, as root inside the container tests/e2e.sh
# starts (CachyOS, systemd). The workstation installs cachy-borg from a
# package repository made as a release makes it (ci/build-repo.sh), signed
# with the test's own key, in /srv/packages/latest, and later updates from
# the same address. Its /home and /data are Btrfs subvolumes on a loop
# device; its Borg server is sshd on 127.0.0.1:2222 with a forced borg
# serve, as on a Storage Box.
#
#   --detach   stop everything using the loop device and detach it
#              (tests/e2e.sh's cleanup)
set -Eeuo pipefail

readonly IMG=/var/tmp/workstation.img LOOP_FILE=/run/e2e-loop
readonly ETC=/etc/cachy-borg CONF=/etc/cachy-borg/config.toml
readonly STATE=/var/lib/cachy-borg/state.json
readonly NOTIFY_LOG=/run/e2e-notify.log HC_LOG=/run/e2e-healthchecks.log
readonly MARKER=/data/projects/during-backup.txt
readonly PACKAGES=/srv/packages KEYS=/root/e2e-keys

step() { printf '\n\033[1m--> %s\033[0m\n' "$*"; }
fail() {
  printf '\033[31mFAIL: %s\033[0m\n' "$*" >&2
  journalctl -u cachy-borg --no-pager -n 60 >&2 || true
  exit 1
}
ok() { printf '    ok: %s\n' "$*"; }
trap 'fail "line $LINENO: $BASH_COMMAND"' ERR
# docker exec starts with umask 0000; sshd refuses group-writable files.
umask 022

if [[ ${1:-} == --detach ]]; then
  systemctl stop cachy-borg.service cachy-borg.timer 2>/dev/null || true
  umount /mnt/top /data /home 2>/dev/null || true
  [[ -f $LOOP_FILE ]] && losetup -d "$(cat "$LOOP_FILE")"
  exit 0
fi

state() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]] or "")' "$STATE" "$1"; }
# Starts the service, waits for it, and prints systemd's result for it.
run_service() {
  systemctl start cachy-borg.service >/dev/null 2>&1 || true
  systemctl show -p Result --value cachy-borg.service
}
expect_result() {
  local result
  result=$(run_service)
  [[ $result == "$1" && $(state last_result) == "$2" ]] ||
    fail "expected $1 and $2, got $result and $(state last_result): $(state last_message)"
  ok "the run: $2 ($(state last_message))"
}
archives() { cachy-borg borg list --short "$@"; }
latest() { archives --last 1; }
contents() { cachy-borg borg list --short "::$1"; }
has() { grep -qxF -- "$2" <<<"$1"; }
# Output first, then grep: grep -q ending a pipe early would fail the
# writer (SIGPIPE), and pipefail the line.
says() { grep -q -- "$2" <<<"$1"; }
no_snapshots_left() {
  mount -o subvolid=5 "$(cat "$LOOP_FILE")" /mnt/top
  local left="" entry
  for entry in /mnt/top/.cachy-borg/* /mnt/top/.cachy-borg/.[!.]*; do
    [[ -e $entry && ${entry##*/} != keep-me ]] && left+=" ${entry##*/}"
  done
  umount /mnt/top
  [[ -z $left ]] || fail "snapshots left behind: $left"
  ! says "$(findmnt -rn -o TARGET)" '^/run/cachy-borg' || fail "mounts left behind in the host's namespace"
  ok "no snapshot or mount left behind"
}
write_config() {
  cat >"$CONF" <<EOF
[repository]
url = "ssh://storagebox@127.0.0.1:2222/./workstation"

[backup]
paths = ["/home", "/data/projects", "/opt/live"]
exclude = ["sh:home/alice/excluded-by-pattern"]
$1

[retention]
keep_within = ""
keep_hourly = 1

[maintenance]
check_interval_hours = 1
check_max_minutes = 1

[notify]
healthchecks_url = "http://127.0.0.1:8099/ping/e2e"
EOF
}

# Makes a signing key NAME: KEYS/NAME.asc (public) and KEYS/NAME.secret.
new_key() {
  local home
  home=$(mktemp -d)
  gpg --homedir "$home" --batch --quiet --passphrase '' --quick-gen-key "cachy-borg e2e $1" ed25519 sign never
  mkdir -p "$KEYS"
  gpg --homedir "$home" --batch --armor --export >"$KEYS/$1.asc"
  gpg --homedir "$home" --batch --armor --export-secret-keys >"$KEYS/$1.secret"
  gpgconf --homedir "$home" --kill gpg-agent
  rm -rf "$home"
}
# Builds the checkout SRC into the repository PACKAGES/DIR, signed with KEY.
release() {
  PACKAGE_SIGNING_KEY=$(cat "$KEYS/$3.secret") "$1/ci/build-repo.sh" "$PACKAGES/$2" >/dev/null
}
# Points PACKAGES/latest at DIR, as GitHub's latest release, and runs
# pacman -Syu from it with the trusted key.
update_from() {
  ln -sfn "$1" "$PACKAGES/latest"
  /src/ci/install-from-repo.sh "$PACKAGES/latest" "$KEYS/trusted.asc" 2>&1
}

step "The package: a release's signed repository, installed as README.md says"
version=$(sed -n 's/^pkgver=//p' /src/PKGBUILD)
new_key trusted
release /src 1 trusted
for f in cachy-borg-"$version"-1-any.pkg.tar.zst{,.sig} cachy-borg.{db,files}{,.sig}; do
  [[ -f $PACKAGES/1/$f ]] || fail "the release has no $f: $(ls "$PACKAGES/1")"
done
assets=("$PACKAGES/1"/*)
((${#assets[@]} == 6)) || fail "the release holds more than its six files: $(ls "$PACKAGES/1")"
out=$(update_from 1) || fail "pacman: $out"
[[ $(pacman -Q cachy-borg) == "cachy-borg $version-1" ]] || fail "installed: $(pacman -Q cachy-borg)"
says "$out" "backs nothing up until it is set up" || fail "no word on setting it up: $out"
for f in /usr/bin/cachy-borg /usr/lib/systemd/system/cachy-borg.service /usr/lib/systemd/system/cachy-borg.timer \
  /usr/share/doc/cachy-borg/config.example.toml /usr/share/licenses/cachy-borg/LICENSE; do
  pacman -Qo "$f" >/dev/null || fail "the package does not hold $f"
done
[[ $(stat -c %a "$ETC") == 700 ]] || fail "$ETC is not 0700"
grep -qx 'ExecStart=/usr/bin/cachy-borg run' /usr/lib/systemd/system/cachy-borg.service
systemd-analyze verify /usr/lib/systemd/system/cachy-borg.service /usr/lib/systemd/system/cachy-borg.timer
ok "cachy-borg $version installed, its signatures checked; systemd-analyze verify passes"

step "A workstation: Btrfs subvolumes @home and @data on a loop device"
truncate -s 2G "$IMG"
losetup -f --show "$IMG" >"$LOOP_FILE"
LOOP=$(cat "$LOOP_FILE")
mkfs.btrfs -q -f "$LOOP"
mkdir -p /mnt/top /data
mount "$LOOP" /mnt/top
btrfs -q subvolume create /mnt/top/@home /mnt/top/@data
umount /mnt/top
mount -o subvol=@home "$LOOP" /home
mount -o subvol=@data "$LOOP" /data
useradd -m -u 1000 alice
runuser -u alice -- sh -euc '
  cd /home/alice
  echo "the document" >doc.txt
  mkdir -p .cache/app excluded-by-pattern skip build
  echo cache >.cache/app/c
  echo x >excluded-by-pattern/f
  touch skip/.nobackup && echo x >skip/file
  printf "Signature: 8a477f597d28d172789f06886806bc55\n" >build/CACHEDIR.TAG && echo x >build/out.bin
  btrfs -q subvolume create vm && echo disk >vm/disk.img'
mkdir -p /data/projects /data/other /opt/live
echo p >/data/projects/p.txt
echo o >/data/other/o.txt
echo live >/opt/live/l.txt
echo before >"$MARKER" && chmod 666 "$MARKER"
ok "files in place"

step "A Borg server: sshd on 127.0.0.1:2222, borg serve forced"
useradd -m -d /srv/storagebox -s /bin/sh storagebox
# sshd refuses even a key to an account whose password is locked (!).
usermod -p '*' storagebox
mkdir -p /etc/storagebox
ssh-keygen -q -t ed25519 -N '' -f /etc/storagebox/host_ed25519
: >/etc/storagebox/authorized_keys
cat >/etc/storagebox/sshd_config <<'EOF'
Port 2222
ListenAddress 127.0.0.1
HostKey /etc/storagebox/host_ed25519
AuthorizedKeysFile /etc/storagebox/authorized_keys
AllowUsers storagebox
PasswordAuthentication no
KbdInteractiveAuthentication no
PidFile none
# The first init fails to log in on purpose; no penalty for the next.
PerSourcePenalties no
EOF
# Each connection writes its number into $MARKER: an archive made from a
# snapshot holds the number from before borg create connected.
cat >/usr/local/bin/storagebox-serve <<EOF
#!/bin/sh
n=\$((\$(cat /srv/storagebox/connections 2>/dev/null || echo 0) + 1))
echo "\$n" >/srv/storagebox/connections
echo "connection \$n" >$MARKER
exec borg serve --restrict-to-path /srv/storagebox
EOF
chmod 755 /usr/local/bin/storagebox-serve
cat >/etc/systemd/system/storagebox.service <<'EOF'
[Service]
ExecStart=/usr/bin/sshd -D -e -f /etc/storagebox/sshd_config
EOF
systemctl daemon-reload
systemctl start storagebox
ok "listening"

step "Watchers: a healthchecks server, and alice's session bus"
cat >/usr/local/bin/fake-healthchecks <<'EOF'
#!/usr/bin/python3
import http.server

class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode(errors="replace")
        with open("/run/e2e-healthchecks.log", "a") as log:
            log.write(f"{self.path} {body.splitlines()[0] if body else ''}\n")
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"OK")

    def log_message(self, *args):
        pass

http.server.HTTPServer(("127.0.0.1", 8099), Handler).serve_forever()
EOF
systemd-run -q --unit=fake-healthchecks /usr/bin/python3 /usr/local/bin/fake-healthchecks
loginctl enable-linger alice
for _ in $(seq 30); do [[ -S /run/user/1000/bus ]] && break; sleep 1; done
# No notification daemon runs here: the monitor records each Notify call.
systemd-run -q --unit=notify-monitor --uid=alice -E DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
  -p StandardOutput="file:$NOTIFY_LOG" busctl --user monitor --match interface=org.freedesktop.Notifications
sleep 1
notified() { grep -c "STRING \"$1\";" "$NOTIFY_LOG" || true; }
pinged() { grep -c "^$1 " "$HC_LOG" || true; }
ok "watching"

step "init: passphrase, SSH key, the server's host key, the repository"
write_config ""
fingerprint=$(ssh-keygen -lf /etc/storagebox/host_ed25519.pub | awk '{print $2}')
if out=$(cachy-borg init --host-key SHA256:wrong 2>&1); then fail "init trusted a wrong host key"; fi
grep -q "offers no key with fingerprint SHA256:wrong" <<<"$out" || fail "init: $out"
[[ ! -e $ETC/known_hosts ]] || fail "init wrote known_hosts for a wrong fingerprint"
if out=$(cachy-borg init --host-key "$fingerprint" 2>&1); then fail "init passed without the key on the server"; fi
grep -q "Install the public key above on the server" <<<"$out" || fail "init: $out"
[[ $(stat -c %a "$ETC/passphrase") == 600 ]] || fail "the passphrase is not 0600"
echo "command=\"/usr/local/bin/storagebox-serve\",restrict $(cat "$ETC/ssh_key.pub")" >/etc/storagebox/authorized_keys
says "$(cachy-borg init --host-key "$fingerprint")" "Created the repository"
[[ $(stat -c %a "$ETC/repository-key.txt") == 600 ]] || fail "the exported key is not 0600"
says "$(cachy-borg init)" "The repository exists and opens with this passphrase"
ok "the repository exists; its key is exported"

step "plan"
plan=$(cachy-borg plan)
grep -qF "/home: snapshot of Btrfs subvolume /home (on $LOOP)" <<<"$plan" || fail "plan: $plan"
grep -qF "/data/projects: snapshot of Btrfs subvolume /data, projects" <<<"$plan" || fail "plan: $plan"
grep -qF "/opt/live: live (overlay: no snapshots)" <<<"$plan" || fail "plan: $plan"
ok "snapshots for /home and /data/projects, /opt/live live"

step "A backup, from the timer's service"
before=$(cat /srv/storagebox/connections)
expect_result success ok
archive=$(latest)
[[ $archive == workstation-20* && $(state last_archive) == "$archive" ]] || fail "archive name: $archive"
files=$(contents "$archive")
for path in home/alice/doc.txt data/projects/p.txt opt/live/l.txt home/alice/vm; do
  has "$files" "$path" || fail "$path is not in the archive"
done
for path in home/alice/.cache/app/c home/alice/excluded-by-pattern/f home/alice/skip/file home/alice/build/out.bin \
  home/alice/vm/disk.img data/other/o.txt; do
  ! has "$files" "$path" || fail "$path is in the archive"
done
ok "the paths are in the archive; caches, exclusions, the nested subvolume and other directories are not"
# The probe was connection before+1; borg create, connection before+2,
# changed the file after the snapshot was taken.
saved=$(cachy-borg borg extract --stdout "::$archive" "${MARKER#/}")
[[ $saved == "connection $((before + 1))" ]] || fail "the archive holds '$saved', not the snapshot's 'connection $((before + 1))'"
ok "the archive holds the file as the snapshot froze it ('$saved'; now '$(cat "$MARKER")')"
no_snapshots_left
[[ -n $(state last_check) && -n $(state last_compact) ]] || fail "no check or compact recorded"
[[ $(pinged /ping/e2e) == 1 ]] || fail "healthchecks: $(cat "$HC_LOG")"
ok "compact and check ran; healthchecks pinged"

step "A snapshot left by a crash is deleted; anything else there is not"
mount -o subvolid=5 "$LOOP" /mnt/top
btrfs -q subvolume snapshot -r /mnt/top/@home /mnt/top/.cachy-borg/257
mkdir /mnt/top/.cachy-borg/keep-me
umount /mnt/top
expect_result success ok
mount -o subvolid=5 "$LOOP" /mnt/top
[[ $(ls -A /mnt/top/.cachy-borg) == keep-me ]] || fail "left: $(ls -A /mnt/top/.cachy-borg)"
umount /mnt/top
says "$(journalctl -u cachy-borg --no-pager)" "keep-me is not a read-only snapshot, so not cachy-borg's: left alone"
ok "the leftover snapshot went; keep-me stayed"

step "Offline: the run is skipped, nothing is told"
systemctl stop storagebox
expect_result success skipped
says "$(state last_message)" "cannot be reached"
[[ $(pinged /ping/e2e/log) == 1 ]] || fail "healthchecks: $(cat "$HC_LOG")"
no_snapshots_left
systemctl start storagebox

step "A failure is told once; the recovery too"
cp "$ETC/passphrase" /root/passphrase.good
echo wrong >"$ETC/passphrase"
expect_result exit-code failed
says "$(state last_message)" "does not open the repository"
expect_result exit-code failed
cp /root/passphrase.good "$ETC/passphrase"
expect_result success ok
systemctl stop notify-monitor
[[ $(notified "Backup failed") == 1 ]] || fail "notifications: $(grep STRING "$NOTIFY_LOG")"
[[ $(notified "Backups work again") == 1 ]] || fail "notifications: $(grep STRING "$NOTIFY_LOG")"
[[ $(pinged /ping/e2e/fail) == 2 ]] || fail "healthchecks: $(cat "$HC_LOG")"
ok "alice was told once of the failure and once of the recovery; healthchecks got both failures"

step "Stopped during borg create: Borg leaves a checkpoint, the next run goes on"
head -c 8M /dev/urandom >/home/alice/big.bin
write_config "upload_limit_kib = 128"
systemctl start --no-block cachy-borg.service
for _ in $(seq 60); do pgrep -f "borg create" >/dev/null && break; sleep 1; done
sleep 8
systemctl stop cachy-borg.service
[[ $(state last_result) == interrupted ]] || fail "after a stop: $(state last_result): $(state last_message)"
ok "interrupted: $(state last_message)"
no_snapshots_left
says "$(archives --consider-checkpoints)" '\.checkpoint$' || fail "no checkpoint: $(archives --consider-checkpoints)"
write_config ""
expect_result success ok
has "$(contents "$(latest)")" home/alice/big.bin || fail "big.bin is not in the archive"
! says "$(archives --consider-checkpoints)" '\.checkpoint$' || fail "prune left the checkpoint"
ok "the next run finished the backup; prune removed the checkpoint"

step "Prune keeps the last archive of the hour, and the oldest"
count=$(archives | wc -l)
# Four backups so far. Borg keeps the last of the hour and, while a rule
# (keep_daily = 14) has fewer archives than it may keep, the oldest. A third
# when the test ran across midnight.
((count == 2 || count == 3)) || fail "$count archives after prune: $(archives)"
ok "$count archives"

step "Run by hand: its mounts stay in its own namespace; a second run waits for none"
cachy-borg run >/dev/null 2>&1
[[ $(state last_result) == ok ]] || fail "by hand: $(state last_message)"
no_snapshots_left
says "$(flock /run/cachy-borg/lock cachy-borg run 2>&1)" "Another run is in progress"
ok "by hand: ok; a run during another does nothing"

step "Restore a file"
rm -rf /tmp/restore && mkdir /tmp/restore
(cd /tmp/restore && cachy-borg borg extract "::$(latest)" home/alice/doc.txt)
cmp /tmp/restore/home/alice/doc.txt /home/alice/doc.txt
ok "doc.txt restored"

step "status, and the timer"
says "$(cachy-borg status)" "^Last backup: .*$(latest)"
systemctl enable --now cachy-borg.timer
systemctl is-active -q cachy-borg.timer
says "$(systemctl list-timers --no-pager cachy-borg.timer)" cachy-borg.service
ok "status reads; the timer is active"

step "An update signed by a key the workstation does not trust is refused"
next=${version%.*}.$((${version##*.} + 1))
rm -rf /var/tmp/next && mkdir /var/tmp/next
tar -C /src -cf - . | tar -C /var/tmp/next -xf -
sed -i "s/^pkgver=.*/pkgver=$next/" /var/tmp/next/PKGBUILD
sed -i "s/^__version__ = .*/__version__ = \"$next\"/" /var/tmp/next/cachy-borg
new_key untrusted
# Known to pacman, but not signed by its local key: refused, without a
# keyserver.
pacman-key --add "$KEYS/untrusted.asc" >/dev/null
release /var/tmp/next untrusted untrusted
if out=$(update_from untrusted); then fail "pacman took a repository signed by an untrusted key: $out"; fi
says "$out" "PGP signature" || fail "pacman: $out"
[[ $(cachy-borg --version) == "$version" ]] || fail "cachy-borg is now $(cachy-borg --version)"
ok "pacman refused it; cachy-borg $version stays"

step "An update: the next release, from the same address, with pacman -Syu"
cp "$CONF" /root/config.before
release /var/tmp/next 2 trusted
out=$(update_from 2) || fail "pacman: $out"
[[ $(cachy-borg --version) == "$next" && $(pacman -Q cachy-borg) == "cachy-borg $next-1" ]] ||
  fail "after the update: $(pacman -Q cachy-borg): $out"
! says "$out" "backs nothing up" || fail "the update repeated the installation's message: $out"
cmp -s "$CONF" /root/config.before || fail "the update changed $CONF"
[[ -f $ETC/passphrase && -f $ETC/ssh_key && $(stat -c %a "$ETC") == 700 ]] || fail "the update changed $ETC: $(ls -la "$ETC")"
if ! systemctl is-enabled -q cachy-borg.timer || ! systemctl is-active -q cachy-borg.timer; then
  fail "the timer is off after the update"
fi
# pacman's systemd hook reloaded the units the update replaced.
for unit in cachy-borg.service cachy-borg.timer; do
  [[ $(systemctl show -p NeedDaemonReload --value "$unit") == no ]] || fail "systemd still has the old $unit loaded"
done
expect_result success ok
ok "cachy-borg $next: settings, keys and the timer as they were; its first backup is fine"

printf '\n\033[1;32mEnd-to-end test passed.\033[0m\n'

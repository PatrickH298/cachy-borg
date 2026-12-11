# A CachyOS machine for the end-to-end test (tests/e2e.sh), and where a
# release is built and checked (ci/release.sh): systemd, Borg, the Btrfs
# tools, makepkg's needs, and sshd for the test's Borg server.
FROM cachyos/cachyos:latest

ENV container=docker

# Empty unless the test runs behind a TLS-inspecting proxy (TEST_EXTRA_CA).
COPY extra-ca.crt /tmp/extra-ca.crt
RUN if [ -s /tmp/extra-ca.crt ]; then \
      cp /tmp/extra-ca.crt /etc/ca-certificates/trust-source/anchors/extra-ca.crt && trust extract-compat; \
    fi; rm /tmp/extra-ca.crt

RUN pacman -Syu --noconfirm --needed borg btrfs-progs dbus fakeroot openssh python sudo \
    && pacman -Scc --noconfirm

# No console for the first-boot questions or a getty. No udev: in a
# privileged container, its trigger would replay the host's device events.
RUN systemctl mask systemd-firstboot.service getty@.service console-getty.service \
      systemd-udevd.service systemd-udev-trigger.service

STOPSIGNAL SIGRTMIN+3
CMD ["/usr/lib/systemd/systemd"]

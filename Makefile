# Installs cachy-borg. The PKGBUILD runs this; by hand:
#   sudo make install
# DESTDIR stages the files elsewhere (packaging); PREFIX is /usr by default.

PREFIX ?= /usr
BINDIR ?= $(PREFIX)/bin
UNITDIR ?= $(PREFIX)/lib/systemd/system
DOCDIR ?= $(PREFIX)/share/doc/cachy-borg
LICENSEDIR ?= $(PREFIX)/share/licenses/cachy-borg
SYSCONFDIR ?= /etc

.PHONY: install uninstall

install:
	install -Dm755 cachy-borg $(DESTDIR)$(BINDIR)/cachy-borg
	install -dm755 $(DESTDIR)$(UNITDIR)
	sed 's|@bindir@|$(BINDIR)|g' systemd/cachy-borg.service >$(DESTDIR)$(UNITDIR)/cachy-borg.service
	chmod 644 $(DESTDIR)$(UNITDIR)/cachy-borg.service
	install -Dm644 systemd/cachy-borg.timer $(DESTDIR)$(UNITDIR)/cachy-borg.timer
	install -Dm644 config.example.toml $(DESTDIR)$(DOCDIR)/config.example.toml
	install -Dm644 README.md $(DESTDIR)$(DOCDIR)/README.md
	install -Dm644 LICENSE $(DESTDIR)$(LICENSEDIR)/LICENSE
	# Root only: it holds the passphrase and the SSH key.
	install -dm700 $(DESTDIR)$(SYSCONFDIR)/cachy-borg

# Leaves /etc/cachy-borg (the passphrase, the key) and the state alone.
uninstall:
	rm -f $(DESTDIR)$(BINDIR)/cachy-borg
	rm -f $(DESTDIR)$(UNITDIR)/cachy-borg.service $(DESTDIR)$(UNITDIR)/cachy-borg.timer
	rm -rf $(DESTDIR)$(DOCDIR) $(DESTDIR)$(LICENSEDIR)

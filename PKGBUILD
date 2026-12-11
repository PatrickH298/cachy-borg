# Builds cachy-borg from this checkout. A release builds it with
# ci/build-repo.sh into the signed package repository that workstations
# install and update from (README.md, "Installing"). By hand:
#   makepkg -si
# pkgver follows __version__ in cachy-borg, and pkgrel stays 1 (a unit test
# checks both): releases are tagged v<pkgver>, so a change that workstations
# should get bumps pkgver.

pkgname=cachy-borg
pkgver=0.1.0
pkgrel=1
pkgdesc="Hourly Borg backups of a CachyOS workstation, from Btrfs snapshots"
arch=(any)
url="https://github.com/PatrickH298/cachy-borg"
license=(AGPL-3.0-only)
depends=(
  'borg>=1.4'
  'btrfs-progs'
  'openssh'
  'python>=3.12'
  'systemd'
  'util-linux'
)
install=cachy-borg.install

package() {
  make -C "$startdir" DESTDIR="$pkgdir" PREFIX=/usr install
}

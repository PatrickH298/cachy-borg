# Builds cachy-borg from this checkout:
#   makepkg -si
# pkgver follows __version__ in cachy-borg (CI checks they match).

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

package() {
  make -C "$startdir" DESTDIR="$pkgdir" PREFIX=/usr install
}

#!/usr/bin/env bash
#
# Builds Telegrive for Linux into build/linux-release:
#
#   telegrive_<version>_<arch>.deb            for Debian, Ubuntu, Mint and the like,
#                                             which pulls in what it needs
#   telegrive-<version>-1.<machine>.rpm       the same for Fedora and openSUSE
#   telegrive-<version>-1-<machine>.pkg.tar.zst  the same for Arch and Manjaro
#   Telegrive-<version>-<arch>.AppImage       one file that runs on its own
#   telegrive-<version>-linux-<arch>.tar.gz   the app's folder, to unpack anywhere
#
#   tool/build_linux.sh [x64|arm64] [flutter build arguments…]
#
# It builds inside an Ubuntu 24.04 container, so the app runs on any Linux
# with glibc 2.38 and libmpv 2 or newer whatever machine built it,
# and needs Docker and TDLib for the architecture (tool/build_tdlib_linux.sh).
# The container works on a copy of the repository, so Flutter's files for
# the machine outside are left alone. On a Mac, Docker runs x64 through
# emulation, which is slow. Extra arguments go to flutter build, for example
# --dart-define-from-file=telegram_api.json.
#
# LINUX_NATIVE=1 builds on this machine instead, with its own Flutter and
# the packages the container installs below; the app then needs a glibc at
# least as new as the one the build ends by naming.
#
# The folder needs GTK 3, libsecret, AppIndicator and libmpv from the system
# (on Debian and Ubuntu: libgtk-3-0 libsecret-1-0 libayatana-appindicator3-1
# and libmpv2), as the packages say to their package managers; the AppImage carries
# them, except GTK's own libraries, which come with the desktop.
set -euo pipefail

# The Flutter release the app is built with; keep it in step with the one
# the other platforms are built with.
FLUTTER_VERSION=3.47.4

# 24.04, as its libmpv is the libmpv.so.2 that current systems have; one
# built against 22.04's libmpv.so.1 doesn't start on them.
IMAGE=ubuntu:24.04

# linuxdeploy gathers the libraries into the AppImage, and appimagetool packs
# it with the AppImage runtime, which needs no FUSE 2 on the system. All
# three publish their builds as a continuous release.
LINUXDEPLOY=https://github.com/linuxdeploy/linuxdeploy/releases/download/continuous
APPIMAGETOOL=https://github.com/AppImage/appimagetool/releases/download/continuous
RUNTIME=https://github.com/AppImage/type2-runtime/releases/download/continuous

ID=dev.ragoose.telegrive

root="$(cd "$(dirname "$0")/.." && pwd)"

case "${1:-$(uname -m)}" in
  x64 | x86_64 | amd64) arch=x64 machine=x86_64 deb_arch=amd64 docker_platform=linux/amd64 ;;
  arm64 | aarch64) arch=arm64 machine=aarch64 deb_arch=arm64 docker_platform=linux/arm64 ;;
  *) echo "usage: $0 [x64|arm64] [flutter build arguments…]" >&2; exit 1 ;;
esac
shift || true

out="build/linux-release"

# Outside the container: start it on this script, with the repository
# mounted, and come back once the files are in place.
if [ "${LINUX_IN_CONTAINER:-}" != 1 ] && [ "${LINUX_NATIVE:-}" != 1 ]; then
  command -v docker > /dev/null || { echo "docker is required" >&2; exit 1; }
  [ -f "$root/linux/tdlib/linux-$arch/libtdjson.so" ] ||
    { echo "TDLib for $arch is missing; run tool/build_tdlib_linux.sh $arch first" >&2; exit 1; }
  docker run --rm --platform "$docker_platform" \
    -e LINUX_IN_CONTAINER=1 -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
    -v "$root:/src" -w /src "$IMAGE" tool/build_linux.sh "$arch" "$@"
  ls -l "$root/$out"
  exit 0
fi

if [ "${LINUX_NATIVE:-}" = 1 ]; then
  src="$root"
  cd "$root"
  for tool in dpkg-shlibdeps fpm rpmbuild zstd bsdtar; do
    command -v "$tool" > /dev/null ||
      { echo "$tool is required: sudo apt install dpkg-dev rpm zstd libarchive-tools ruby && sudo gem install fpm" >&2; exit 1; }
  done
else
  src=/src
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends \
    ca-certificates curl git unzip xz-utils zip file rsync dpkg-dev rpm zstd libarchive-tools ruby \
    clang cmake ninja-build pkg-config libstdc++-12-dev \
    libgtk-3-dev liblzma-dev libsecret-1-dev libayatana-appindicator3-dev \
    libmpv-dev libepoxy-dev > /dev/null
  gem install --no-document --silent fpm

  git clone -q --depth 1 --branch "$FLUTTER_VERSION" https://github.com/flutter/flutter.git /opt/flutter
  export PATH="/opt/flutter/bin:$PATH"
  git config --global --add safe.directory /opt/flutter
  flutter config --no-analytics > /dev/null
  flutter precache --linux > /dev/null

  # A copy without what the machine outside built.
  rsync -a --exclude .git --exclude .dart_tool --exclude build \
    --exclude 'macos/Pods' --exclude 'ios/Pods' --exclude 'linux/flutter/ephemeral' /src/ /work/
  cd /work
fi
flutter build linux --release "$@"

version="$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)"
bundle="$PWD/build/linux/$arch/release/bundle"
[ -f "$bundle/lib/libtdjson.so" ] || { echo "$bundle doesn't carry TDLib" >&2; exit 1; }

mkdir -p "$src/$out"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

# What every package shares: the menu entry, the icon, and the details
# software centres show.
cat > "$stage/$ID.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Telegrive
GenericName=Cloud Drive
Comment=Your Telegram account as an unlimited drive
Keywords=Telegram;Drive;Cloud;Backup;Sync;Files;Storage;
Exec=telegrive %U
Icon=$ID
Categories=Utility;FileTools;
StartupWMClass=$ID
StartupNotify=true
Terminal=false
DESKTOP
cat > "$stage/$ID.metainfo.xml" <<METAINFO
<?xml version="1.0" encoding="UTF-8"?>
<component type="desktop-application">
  <id>$ID</id>
  <metadata_license>CC0-1.0</metadata_license>
  <project_license>GPL-3.0-only</project_license>
  <name>Telegrive</name>
  <summary>Your Telegram account as an unlimited drive</summary>
  <description>
    <p>
      Telegrive keeps your files in your own Telegram account, as a drive
      with folders, search and previews, and syncs folders on this computer
      to it.
    </p>
  </description>
  <launchable type="desktop-id">$ID.desktop</launchable>
  <url type="homepage">https://daveragos.github.io/telegrive/</url>
  <url type="vcs-browser">https://github.com/daveragos/telegrive</url>
  <developer id="dev.ragoose">
    <name>Dawit Beyene</name>
  </developer>
  <content_rating type="oars-1.1"/>
  <releases>
    <release version="$version" date="$(date -u +%Y-%m-%d)"/>
  </releases>
</component>
METAINFO
icon="linux/runner/resources/app_icon.png"

# The folder, as telegrive/ in the archive.
cp -a "$bundle" "$stage/telegrive"
tar -C "$stage" -czf "$src/$out/telegrive-$version-linux-$arch.tar.gz" telegrive

# The .deb: the folder in /opt, the command on the PATH, and the libraries
# it links to from the system as dependencies, as dpkg-shlibdeps finds them.
deb="$stage/deb"
mkdir -p "$deb/DEBIAN" "$deb/opt" "$deb/usr/bin" "$deb/usr/share/applications" \
  "$deb/usr/share/icons/hicolor/256x256/apps" "$deb/usr/share/metainfo"
cp -a "$bundle" "$deb/opt/telegrive"
ln -s /opt/telegrive/telegrive "$deb/usr/bin/telegrive"
cp "$stage/$ID.desktop" "$deb/usr/share/applications/"
cp "$stage/$ID.metainfo.xml" "$deb/usr/share/metainfo/"
cp "$icon" "$deb/usr/share/icons/hicolor/256x256/apps/$ID.png"
mkdir -p "$stage/shlibs/debian"
printf 'Source: telegrive\n\nPackage: telegrive\nArchitecture: any\n' > "$stage/shlibs/debian/control"
depends="$(cd "$stage/shlibs" && dpkg-shlibdeps -O --ignore-missing-info -l"$deb/opt/telegrive/lib" \
  -e"$deb/opt/telegrive/telegrive" $(printf -- '-e%s ' "$deb"/opt/telegrive/lib/*.so) 2> /dev/null |
  sed -n 's/^shlibs:Depends=//p')"
[ -n "$depends" ] || { echo "dpkg-shlibdeps found no dependencies" >&2; exit 1; }
cat > "$deb/DEBIAN/control" <<CONTROL
Package: telegrive
Version: $version
Architecture: $deb_arch
Maintainer: Dawit Beyene <daveyeinde@gmail.com>
Installed-Size: $(du -sk "$deb" | cut -f1)
Depends: $depends
Section: utils
Priority: optional
Homepage: https://daveragos.github.io/telegrive/
Description: Your Telegram account as an unlimited drive
 Telegrive keeps your files in your own Telegram account, as a drive with
 folders, search and previews, and syncs folders on this computer to it.
CONTROL
dpkg-deb --root-owner-group -Zxz --build "$deb" "$src/$out/telegrive_${version}_$deb_arch.deb"

# The .rpm, for Fedora and openSUSE, and the package for Arch and Manjaro,
# made by fpm from the same tree. The .rpm asks for the libraries the app
# links to, which every rpm system provides under the same names; Arch's
# packages have one name everywhere. libjvm is left out: a plugin links to
# it for Android, and Linux never loads it.
fpm_args=(--force -s dir -C "$deb" --name telegrive --version "$version" --iteration 1
  --architecture "$machine" --license GPL-3.0-only --url https://daveragos.github.io/telegrive/
  --maintainer 'Dawit Beyene <daveyeinde@gmail.com>'
  --description 'Your Telegram account as an unlimited drive' opt usr)
rpm_requires=()
for library in $(readelf -d "$bundle/telegrive" "$bundle"/lib/*.so |
  sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' | sort -u); do
  [ -e "$bundle/lib/$library" ] || [ "$library" = libjvm.so ] ||
    rpm_requires+=(--depends "$library()(64bit)")
done
fpm -t rpm --rpm-os linux "${rpm_requires[@]}" \
  -p "$src/$out/telegrive-$version-1.$machine.rpm" "${fpm_args[@]}"
fpm -t pacman --depends gtk3 --depends libsecret --depends libayatana-appindicator \
  --depends mpv --depends libepoxy --depends zlib \
  -p "$src/$out/telegrive-$version-1-$machine.pkg.tar.zst" "${fpm_args[@]}"

# The AppImage: the folder under usr/bin, with what it links to gathered
# into usr/lib by linuxdeploy, and a desktop entry and icon for menus.
appdir="$stage/Telegrive.AppDir"
mkdir -p "$appdir/usr/bin" "$appdir/usr/share/applications" \
  "$appdir/usr/share/icons/hicolor/256x256/apps" "$appdir/usr/share/metainfo"
cp -a "$bundle/." "$appdir/usr/bin/"
cp "$stage/$ID.desktop" "$appdir/usr/share/applications/"
cp "$stage/$ID.metainfo.xml" "$appdir/usr/share/metainfo/$ID.appdata.xml"
cp "$icon" "$appdir/usr/share/icons/hicolor/256x256/apps/$ID.png"

# The tools are kept between builds, as they are slow to fetch.
tools="$src/build/appimage-tools"
mkdir -p "$tools"
[ -x "$tools/linuxdeploy-$machine" ] || curl -fsSL -o "$tools/linuxdeploy-$machine" "$LINUXDEPLOY/linuxdeploy-$machine.AppImage"
[ -x "$tools/appimagetool-$machine" ] || curl -fsSL -o "$tools/appimagetool-$machine" "$APPIMAGETOOL/appimagetool-$machine.AppImage"
[ -f "$tools/runtime-$machine" ] || curl -fsSL -o "$tools/runtime-$machine" "$RUNTIME/runtime-$machine"
chmod +x "$tools/linuxdeploy-$machine" "$tools/appimagetool-$machine"
# Docker has no FUSE, so both run unpacked.
export APPIMAGE_EXTRACT_AND_RUN=1
# What the desktop itself provides stays out: GTK and GLib, which load the
# system's own themes and modules and break beside a copy of a different
# version, and the graphics, video and sound libraries that must match the
# system's drivers and servers.
excluded=(
  'libglib-2.0.so*' 'libgobject-2.0.so*' 'libgio-2.0.so*' 'libgmodule-2.0.so*' 'libgthread-2.0.so*'
  'libgtk-3.so*' 'libgdk-3.so*' 'libgdk_pixbuf-2.0.so*' 'libatk*' 'libatspi*' 'libepoxy*'
  'libpango*' 'libcairo*' 'libharfbuzz*' 'libfontconfig*' 'libfreetype*'
  'libwayland-*' 'libX*' 'libxcb*' 'libxkbcommon*' 'libdrm*' 'libgbm*' 'libEGL*' 'libGL*'
  'libva*' 'libvdpau*' 'libvulkan*'
  'libasound*' 'libpulse*' 'libpipewire*' 'libjack*' 'libdbus-1*' 'libsystemd*' 'libudev*'
)
exclude_args=()
for library in "${excluded[@]}"; do exclude_args+=(--exclude-library "$library"); done
# Every library of the folder goes into usr/lib, where linuxdeploy points
# the app: TDLib, SQLite and PDFium are opened by name rather than linked,
# so it wouldn't find them there on its own.
library_args=()
for library in "$appdir"/usr/bin/lib/*.so; do library_args+=(--library "$library"); done
"$tools/linuxdeploy-$machine" --appdir "$appdir" "${exclude_args[@]}" "${library_args[@]}" \
  --executable "$appdir/usr/bin/telegrive" \
  --desktop-file "$appdir/usr/share/applications/$ID.desktop" \
  --icon-file "$appdir/usr/share/icons/hicolor/256x256/apps/$ID.png"
ARCH="$machine" "$tools/appimagetool-$machine" --runtime-file "$tools/runtime-$machine" \
  "$appdir" "$src/$out/Telegrive-$version-$arch.AppImage"

cd "$src/$out"
cp "$src/linux/INSTALL.md" INSTALL-LINUX.md
sha256sum -- "telegrive_${version}_$deb_arch.deb" "telegrive-$version-1.$machine.rpm" \
  "telegrive-$version-1-$machine.pkg.tar.zst" "Telegrive-$version-$arch.AppImage" \
  "telegrive-$version-linux-$arch.tar.gz" > "SHA256SUMS-linux-$arch.txt"
[ -z "${HOST_UID:-}" ] || chown -R "$HOST_UID:$HOST_GID" "$src/$out" "$tools"

# The newest glibc the app asks for, which is the oldest Linux it runs on.
echo "Needs glibc $(objdump -T "$bundle/telegrive" "$bundle"/lib/*.so 2> /dev/null |
  grep -o 'GLIBC_[0-9.]*' | sort -uV | tail -1 | cut -d_ -f2) or newer"
ls -l "$src/$out"

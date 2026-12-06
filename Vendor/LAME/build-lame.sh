#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
dest="${1:?Supply an absolute path for the universal lame executable}"
archive="$PWD/lame-4.0.tar.gz"
echo "3df5124d5ad3a98312ffd7ba6a9b36230e4f8a3e66d3ce0f425e336c32d216eb  $archive" | shasum -a 256 -c -
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
pkgconf="${PKG_CONFIG:-$(command -v pkg-config || command -v pkgconf || true)}"
if [[ ! -x "$pkgconf" ]]; then
  echo "Rebuilding LAME requires pkgconf (pkg-config)." >&2
  exit 1
fi
ln -s "$pkgconf" "$stage/pkg-config"
export PKG_CONFIG="$stage/pkg-config"
tar -xzf "$archive" -C "$stage"
src="$stage/lame-4.0"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
for cpu in arm64 x86_64; do
  mkdir "$stage/$cpu"
  host_cpu="$cpu"
  if [[ "$cpu" == arm64 ]]; then host_cpu=aarch64; fi
  (
    cd "$stage/$cpu"
    export MACOSX_DEPLOYMENT_TARGET=15.0
    export CC=/usr/bin/clang
    # The encoder-only frontend calls setlocale even when iconv is unavailable.
    export CFLAGS="-include locale.h -O2 -arch $cpu -isysroot $sdk"
    export LDFLAGS="-arch $cpu -isysroot $sdk"
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    "$src/configure" --host="$host_cpu-apple-darwin" --disable-decoder \
      --disable-shared --enable-static --disable-nasm --with-fileio=lame > configure.log 2>&1 || { tail -60 configure.log; exit 1; }
    make -j4 > build.log 2>&1 || { tail -70 build.log; exit 1; }
  )
done
lipo -create "$stage/arm64/frontend/lame" "$stage/x86_64/frontend/lame" -output "$dest"
lipo "$dest" -verify_arch arm64 x86_64
codesign --force --sign - --identifier local.audiocapture.lame "$dest"

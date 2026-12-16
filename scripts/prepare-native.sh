#!/bin/zsh
#  Developed by P. Molfese, National Institutes of Health (NIH).
#
#  This software is a "work of the United States Government" prepared by a federal
#  employee as part of official duties. As such, it is not subject to copyright
#  protection within the United States (17 U.S.C. § 105). International copyrights
#  may apply.

set -euo pipefail
cd "${0:A:h:h}"
DEPENDENCIES="$PWD/.build/dependencies"
ARCHIVE_SOURCE="$DEPENDENCIES/libarchive-3.8.4"
ARCHIVE_BUILD="$DEPENDENCIES/archive-build"
mkdir -p "$DEPENDENCIES" .build/module-cache
if [[ ! -f "$ARCHIVE_BUILD/libarchive/libarchive.a" ]]; then
  if [[ ! -f "$DEPENDENCIES/libarchive-3.8.4.tar.xz" ]]; then
    curl --fail --location --retry 3 'https://github.com/libarchive/libarchive/releases/download/v3.8.4/libarchive-3.8.4.tar.xz' -o "$DEPENDENCIES/libarchive-3.8.4.tar.xz"
  fi
  print -r -- 'c7b847b57feacf5e182f4d14dd6cae545ac6843d55cb725f58e107cdf1c9ad73  '"$DEPENDENCIES/libarchive-3.8.4.tar.xz" | shasum -a 256 --check
  if [[ ! -d "$ARCHIVE_SOURCE" ]]; then tar -xf "$DEPENDENCIES/libarchive-3.8.4.tar.xz" -C "$DEPENDENCIES"; fi
  cmake -S "$ARCHIVE_SOURCE" -B "$ARCHIVE_BUILD" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DBUILD_SHARED_LIBS=OFF \
    -DENABLE_OPENSSL=OFF -DENABLE_MBEDTLS=OFF -DENABLE_LIBB2=OFF \
    -DENABLE_LZ4=OFF -DENABLE_ZSTD=OFF -DENABLE_LZMA=OFF -DENABLE_BZip2=OFF \
    -DENABLE_LIBXML2=OFF -DENABLE_EXPAT=OFF -DENABLE_PCREPOSIX=OFF -DENABLE_PCRE2POSIX=OFF \
    -DENABLE_ACL=OFF -DENABLE_XATTR=OFF -DENABLE_TEST=OFF \
    -DENABLE_TAR=OFF -DENABLE_CPIO=OFF -DENABLE_CAT=OFF -DENABLE_UNZIP=OFF \
    -DCMAKE_IGNORE_PREFIX_PATH='/opt/homebrew;/usr/local'
  cmake --build "$ARCHIVE_BUILD" --target archive_static -j 6
fi
xcrun clang++ -std=c++17 -O2 -mmacosx-version-min=14.0 -I "$ARCHIVE_SOURCE/libarchive" \
  -I "$ARCHIVE_BUILD" -c BIDSwiz/Native/BIDSwizNative.cpp -o .build/BIDSwizNative.o

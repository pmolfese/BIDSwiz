#!/bin/zsh
#  Developed by P. Molfese, National Institutes of Health (NIH).
#
#  This software is a "work of the United States Government" prepared by a federal
#  employee as part of official duties. As such, it is not subject to copyright
#  protection within the United States (17 U.S.C. § 105). International copyrights
#  may apply.

# Produce macOS asset-catalog sizes and an ICNS from the approved master artwork.
set -euo pipefail
cd "${0:A:h:h}"
MASTER="$PWD/artwork/bidswiz-icon-master.png"
CATALOG="$PWD/BIDSwiz/Assets.xcassets/AppIcon.appiconset"
ICONSET="$PWD/.build/AppIcon.iconset"
mkdir -p "$CATALOG" "$ICONSET"
for pixels in 16 32 64 128 256 512 1024; do
  sips -z "$pixels" "$pixels" "$MASTER" --out "$CATALOG/icon-${pixels}.png" > /dev/null
done
for points in 16 32 128 256 512; do
  cp "$CATALOG/icon-${points}.png" "$ICONSET/icon_${points}x${points}.png"
  retina=$((points * 2))
  cp "$CATALOG/icon-${retina}.png" "$ICONSET/icon_${points}x${points}@2x.png"
done
iconutil --convert icns "$ICONSET" --output "$PWD/.build/BIDSwiz.icns"

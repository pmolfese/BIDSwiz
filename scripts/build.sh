#!/bin/zsh
#  Developed by P. Molfese, National Institutes of Health (NIH).
#
#  This software is a "work of the United States Government" prepared by a federal
#  employee as part of official duties. As such, it is not subject to copyright
#  protection within the United States (17 U.S.C. § 105). International copyrights
#  may apply.

set -euo pipefail
cd "${0:A:h:h}"
./scripts/prepare-native.sh
APP="$PWD/.build/BIDSwiz.app"
mkdir -p "$APP/Contents/MacOS"
./scripts/generate-icon.sh
# Resources are generated from the current inputs, so removed dependencies and
# cached files from previous builds cannot remain in the application bundle.
rm -rf "$APP/Contents/Resources"
mkdir -p "$APP/Contents/Resources"
cp .build/BIDSwiz.icns "$APP/Contents/Resources/BIDSwiz.icns"
cp -R BIDSwiz/Resources/Licenses "$APP/Contents/Resources/"
cp LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>BIDSwiz</string>
<key>CFBundleDisplayName</key><string>BIDSwiz</string>
<key>CFBundleIdentifier</key><string>org.bidswiz.desktop</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.2</string>
<key>CFBundleExecutable</key><string>BIDSwiz</string>
<key>CFBundleIconFile</key><string>BIDSwiz.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$PWD/.build/module-cache" -parse-as-library -O -import-objc-header BIDSwiz/Native/BIDSwiz-Bridging-Header.h BIDSwiz/*.swift .build/ArchiveBridge.o .build/dependencies/archive-build/libarchive/libarchive.a -lc++ -lz -liconv -o "$APP/Contents/MacOS/BIDSwiz"
codesign --force --sign - "$APP"
print -r -- "Built $APP"

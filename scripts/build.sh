#!/bin/zsh
#  Developed by P. Molfese, National Institutes of Health (NIH).
#
#  This software is a "work of the United States Government" prepared by a federal
#  employee as part of official duties. As such, it is not subject to copyright
#  protection within the United States (17 U.S.C. § 105). International copyrights
#  may apply.

# An explicit "sh scripts/build.sh" bypasses the zsh shebang.
if [ -z "${ZSH_VERSION:-}" ]; then
  exec /bin/zsh "$0" "$@"
fi

set -euo pipefail
cd "${0:A:h:h}"
if ! xcrun --sdk macosx --find swiftc >/dev/null 2>&1; then
  print -u2 -- "Install Xcode or the macOS Command Line Tools (xcode-select --install), then run this script again."
  exit 1
fi
mkdir -p .build/module-cache
stage=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
APP="$stage/BIDSwiz.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$stage/AppIcon.iconset"
for points in 16 32 128 256 512; do
  cp "BIDSwiz/Assets.xcassets/AppIcon.appiconset/icon-${points}.png" "$stage/AppIcon.iconset/icon_${points}x${points}.png"
  cp "BIDSwiz/Assets.xcassets/AppIcon.appiconset/icon-$((points * 2)).png" "$stage/AppIcon.iconset/icon_${points}x${points}@2x.png"
done
iconutil --convert icns "$stage/AppIcon.iconset" --output "$APP/Contents/Resources/BIDSwiz.icns"
cp BIDSwiz/Modalities/MRI/Resources/heudiconv.py.template BIDSwiz/Modalities/MRI/Resources/bids-mri-*.json BIDSwiz/Modalities/MRI/Resources/defacer-*.nii.gz "$APP/Contents/Resources/"
cp BIDSwiz/PrivacyInfo.xcprivacy BIDSwiz/App/Credits.rtf LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
# The app and its embedded extension share project-level versions.
project=BIDSwiz.xcodeproj/project.xcproj
version=$(plutil -extract build-settings.MARKETING_VERSION raw "$project")
build_number=$(plutil -extract build-settings.CURRENT_PROJECT_VERSION raw "$project")
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>BIDSwiz</string>
<key>CFBundleDisplayName</key><string>BIDSwiz</string>
<key>CFBundleIdentifier</key><string>org.bidswiz.desktop</string>
<key>CFBundleExecutable</key><string>BIDSwiz</string>
<key>CFBundleIconFile</key><string>BIDSwiz.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
/usr/libexec/PlistBuddy -c 'Merge BIDSwiz/Info.plist' "$APP/Contents/Info.plist"
plutil -insert CFBundleShortVersionString -string "$version" "$APP/Contents/Info.plist"
plutil -insert CFBundleVersion -string "$build_number" "$APP/Contents/Info.plist"
arch=$(uname -m)

# Keep the local build's bundle identifier and sign its nested extension first.
extension="$APP/Contents/PlugIns/BIDSwizQuickLook.appex"
info="$extension/Contents/Info.plist"
mkdir -p "$extension/Contents/MacOS"
cp BIDSwizQuickLook/Info.plist "$info"
plutil -insert CFBundleName -string BIDSwizQuickLook "$info"
plutil -insert CFBundleExecutable -string BIDSwizQuickLook "$info"
plutil -insert CFBundleIdentifier -string org.bidswiz.desktop.quicklook "$info"
plutil -insert CFBundlePackageType -string 'XPC!' "$info"
plutil -insert CFBundleShortVersionString -string "$version" "$info"
plutil -insert CFBundleVersion -string "$build_number" "$info"
plutil -insert LSMinimumSystemVersion -string 14.0 "$info"
xcrun --sdk macosx swiftc -swift-version 5 -target "$arch-apple-macosx14.0" -module-cache-path "$PWD/.build/module-cache" \
  -parse-as-library -O -application-extension -module-name BIDSwizQuickLook -Xlinker -e -Xlinker _NSExtensionMain \
  BIDSwizQuickLook/**/*.swift -o "$extension/Contents/MacOS/BIDSwizQuickLook"
codesign --force --sign - --entitlements BIDSwizQuickLook/QuickLook.entitlements "$extension"
codesign --verify --strict "$extension"

xcrun --sdk macosx swiftc -swift-version 5 -target "$arch-apple-macosx14.0" -module-cache-path "$PWD/.build/module-cache" \
  -parse-as-library -O -import-objc-header BIDSwiz/Shared/BIDSwiz-Bridging-Header.h \
  BIDSwiz/**/*.swift -lz -o "$APP/Contents/MacOS/BIDSwiz"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
# Replace the previous app only after compilation and signature verification.
if [[ -d .build/BIDSwiz.app ]]; then mv .build/BIDSwiz.app "$stage/previous.app"; fi
if ! mv "$APP" .build/BIDSwiz.app; then
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" .build/BIDSwiz.app; fi
  exit 1
fi
print -r -- "Built $PWD/.build/BIDSwiz.app for $arch."
print -r -- "Launch with: open .build/BIDSwiz.app"

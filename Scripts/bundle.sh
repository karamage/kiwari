#!/bin/sh
# Builds dist/Kiwari.app, with the `kiwari` command line tool inside.
#   Scripts/bundle.sh            release build
#   CONFIG=debug Scripts/bundle.sh
set -e
cd "$(dirname "$0")/.."
CONFIG="${CONFIG:-release}"
VERSION="$(sed -n 's/.*kiwariVersion = "\(.*\)".*/\1/p' Sources/KiwariCore/Export/Drawings.swift)"
swift build -c "$CONFIG" --product KiwariApp
swift build -c "$CONFIG" --product kiwari
BIN="$(swift build -c "$CONFIG" --show-bin-path)"
APP="dist/Kiwari.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/Examples"
cp "$BIN/KiwariApp" "$APP/Contents/MacOS/Kiwari"
cp "$BIN/kiwari" "$APP/Contents/Helpers/kiwari"
cp Examples/*.kiwari "$APP/Contents/Resources/Examples/"
ICONS="$(mktemp -d)/Kiwari.iconset"
swift Scripts/icon.swift "$ICONS"
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/Kiwari.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Kiwari</string>
<key>CFBundleIdentifier</key><string>dev.kiwari.Kiwari</string>
<key>CFBundleExecutable</key><string>Kiwari</string>
<key>CFBundleIconFile</key><string>Kiwari</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>ja</string></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.graphics-design</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Kiwari Building</string><key>CFBundleTypeRole</key><string>Editor</string>
<key>LSHandlerRank</key><string>Owner</string><key>LSItemContentTypes</key><array><string>dev.kiwari.building</string></array>
</dict></array>
<key>UTExportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>dev.kiwari.building</string><key>UTTypeDescription</key><string>Kiwari Building</string>
<key>UTTypeConformsTo</key><array><string>public.plain-text</string></array>
<key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>kiwari</string></array></dict>
</dict></array>
</dict></plist>
PLIST
# Ad-hoc signature: enough to run on the Mac that built it. Set SIGN_ID to a Developer ID to distribute.
codesign --force --sign "${SIGN_ID:--}" "$APP/Contents/Helpers/kiwari"
codesign --force --sign "${SIGN_ID:--}" "$APP"
echo "Built $APP ($VERSION)"

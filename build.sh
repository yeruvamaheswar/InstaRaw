#!/bin/sh
# Builds dist/InstaRaw.app and dist/InstaRaw.zip for Apple silicon and Intel Macs.
set -eu
cd "$(dirname "$0")"
version=1.1.0
set -- -c release --arch arm64 --arch x86_64
swift build "$@" --product InstaRaw
app=dist/InstaRaw.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build "$@" --show-bin-path)/InstaRaw" "$app/Contents/MacOS/"
# Debug records hold the folder names of the Mac that built the app.
strip -S -x "$app/Contents/MacOS/InstaRaw"
cp assets/InstaRaw.icns "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>InstaRaw</string>
<key>CFBundleIconFile</key><string>InstaRaw</string>
<key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
<key>CFBundleExecutable</key><string>InstaRaw</string>
<key>CFBundleIdentifier</key><string>io.github.yeruvamaheswar.instaraw</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSDesktopFolderUsageDescription</key><string>InstaRaw lists the photos beside the one you open.</string>
<key>NSDocumentsFolderUsageDescription</key><string>InstaRaw lists the photos beside the one you open.</string>
<key>NSDownloadsFolderUsageDescription</key><string>InstaRaw lists the photos beside the one you open.</string>
<key>NSRemovableVolumesUsageDescription</key><string>InstaRaw lists the photos beside the one you open.</string>
<key>NSNetworkVolumesUsageDescription</key><string>InstaRaw lists the photos beside the one you open.</string>
<key>CFBundleDocumentTypes</key><array>
<dict><key>CFBundleTypeName</key><string>Photo</string><key>CFBundleTypeRole</key><string>Viewer</string><key>LSHandlerRank</key><string>Alternate</string><key>LSItemContentTypes</key><array><string>public.image</string></array></dict>
<dict><key>CFBundleTypeName</key><string>Folder</string><key>CFBundleTypeRole</key><string>Viewer</string><key>LSHandlerRank</key><string>None</string><key>LSItemContentTypes</key><array><string>public.folder</string><string>public.volume</string></array></dict>
</array>
</dict></plist>
P
codesign --force --sign - "$app"
ditto -c -k --keepParent "$app" dist/InstaRaw.zip
echo "Built $app $version"

#!/bin/sh
# Builds a release of AiNews from the SwiftPM products:
#
#   dist/AiNews.app          the app, ad-hoc signed, with ainews and install.sh inside
#   dist/AiNews.zip          the archive install.sh and `ainews update` download
#   dist/AiNews.zip.sha256   its SHA-256, published next to it
#   dist/ainews.rb           homebrew/Casks/ainews.rb with this version and checksum
#
#   scripts/release.sh            build only
#   scripts/release.sh --publish  build, then create GitHub release v<version> with gh
#
# The version is Constants.version in Sources/AiNewsCore/Constants.swift. arm64 only:
# macOS 27 does not run on Intel Macs, so an x86_64 slice would never be used.
set -eu
cd "$(dirname "$0")/.."

version=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/AiNewsCore/Constants.swift)
[ -n "$version" ] || { echo "release: no version in Sources/AiNewsCore/Constants.swift" >&2; exit 1; }
bundle_id=io.github.fidok15.AiNews
if [ "${1:-}" = --publish ]; then
    command -v gh >/dev/null || { echo "release: --publish needs the GitHub CLI (gh)" >&2; exit 1; }
    [ -z "$(git status --porcelain)" ] || { echo "release: commit your changes first" >&2; exit 1; }
    git fetch -q origin main
    git merge-base --is-ancestor HEAD origin/main || { echo "release: push this commit to main first" >&2; exit 1; }
fi

swift build -c release --arch arm64
bin=$(swift build -c release --arch arm64 --show-bin-path)

app=dist/AiNews.app
rm -rf dist
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/AiNewsBar" "$bin/ainews" "$app/Contents/MacOS/"
cp scripts/install.sh "$app/Contents/Resources/"
# The MIT licence asks for its notice in every copy, so the app carries it.
cp LICENSE "$app/Contents/Resources/"
# The icon is drawn from the brain SF Symbol at build time; nothing is downloaded.
swift scripts/icon.swift dist/AppIcon.iconset
iconutil -c icns -o "$app/Contents/Resources/AppIcon.icns" dist/AppIcon.iconset
rm -rf dist/AppIcon.iconset

# LSUIElement: a menu bar app, no Dock icon. The code sets the same policy for swift run.
cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleExecutable</key><string>AiNewsBar</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIdentifier</key><string>$bundle_id</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>AiNews</string>
	<key>CFBundleDisplayName</key><string>AiNews</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$version</string>
	<key>CFBundleVersion</key><string>$version</string>
	<key>LSMinimumSystemVersion</key><string>27.0</string>
	<key>LSUIElement</key><true/>
	<key>LSApplicationCategoryType</key><string>public.app-category.news</string>
</dict>
</plist>
EOF
plutil -lint "$app/Contents/Info.plist" >/dev/null

# Ad-hoc signatures (no Developer ID): the nested CLI first, then the bundle that seals it.
# Extended attributes (com.apple.provenance and the like) are not part of the app: cleared
# first, and the archive below leaves them out, so the zip holds no AppleDouble "._" files.
xattr -cr "$app"
codesign --force --sign - --identifier "$bundle_id.cli" "$app/Contents/MacOS/ainews"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

(cd dist && ditto -c -k --norsrc --noextattr --keepParent AiNews.app AiNews.zip && shasum -a 256 AiNews.zip > AiNews.zip.sha256)
# Whoever unpacks by hand uses unzip, not ditto: the signature must hold after that too.
unzip -q dist/AiNews.zip -d dist/unzip-check
codesign --verify --deep --strict dist/unzip-check/AiNews.app
cmp -s LICENSE dist/unzip-check/AiNews.app/Contents/Resources/LICENSE \
    || { echo "release: the archive has no LICENSE" >&2; exit 1; }
rm -rf dist/unzip-check
sha=$(cut -d' ' -f1 dist/AiNews.zip.sha256)

sed -e "s/^  version \".*\"/  version \"$version\"/" -e "s/^  sha256 \".*\"/  sha256 \"$sha\"/" \
    homebrew/Casks/ainews.rb > dist/ainews.rb

echo "Built AiNews $version ($(lipo -archs "$app/Contents/MacOS/AiNewsBar"))"
echo "  $app"
echo "  dist/AiNews.zip  sha256 $sha"
echo "  dist/ainews.rb   the Homebrew cask for this build"

[ "${1:-}" = --publish ] || exit 0
gh release create "v$version" dist/AiNews.zip dist/AiNews.zip.sha256 dist/ainews.rb \
    --repo fidok15/AiNews --target "$(git rev-parse HEAD)" --title "AiNews $version" \
    --notes "Install or update: curl -q -fsSLo install.sh https://raw.githubusercontent.com/fidok15/AiNews/main/scripts/install.sh && sh install.sh"

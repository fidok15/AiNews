#!/bin/sh
# Installs or updates AiNews from the newest GitHub release:
#
#   curl -fsSL https://raw.githubusercontent.com/fidok15/AiNews/main/scripts/install.sh | sh
#
# Downloads AiNews.zip and AiNews.zip.sha256 from github.com/fidok15/AiNews over HTTPS,
# checks the SHA-256 before running anything in the archive, then lets the downloaded
# ainews install itself: the app to ~/Applications (swapped in by one rename), ainews
# linked into ~/.local/bin. `ainews update` runs the copy of this script inside the app.
#
# AiNews is not signed with a Developer ID. curl does not set the quarantine attribute, so
# the app opens without a Gatekeeper prompt; this script removes no quarantine attribute.
#
# AINEWS_RELEASES may point at a file:// copy of the releases, for testing.
set -eu

fail() {
    printf 'AiNews installer: %s\n' "$1" >&2
    exit 1
}

releases=${AINEWS_RELEASES:-https://github.com/fidok15/AiNews/releases}
case $releases in
    https://github.com/fidok15/AiNews/releases | file://*) ;;
    *) fail "AINEWS_RELEASES must be https://github.com/fidok15/AiNews/releases or a file:// URL." ;;
esac

[ "$(uname -s)" = Darwin ] || fail "AiNews runs on macOS only."
os=$(sw_vers -productVersion)
[ "${os%%.*}" -ge 27 ] || fail "AiNews needs macOS 27 or later. This Mac has macOS $os. Nothing was installed."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT INT TERM

fetch() {
    # HTTPS only, also after GitHub's redirect to its download host.
    curl -fsSL --proto '=https,file' --proto-redir '=https' --retry 2 -o "$work/$1" "$releases/latest/download/$1" ||
        fail "Could not download $1 from $releases. Check your connection and try again."
}
echo "Downloading the newest AiNews release..."
fetch AiNews.zip
fetch AiNews.zip.sha256

expected=$(awk '{ print $1; exit }' "$work/AiNews.zip.sha256")
actual=$(shasum -a 256 "$work/AiNews.zip" | awk '{ print $1 }')
case $expected in
    *[!0-9a-f]* | "") fail "The checksum file is not a SHA-256. Nothing was installed." ;;
esac
[ "${#expected}" -eq 64 ] || fail "The checksum file is not a SHA-256. Nothing was installed."
[ "$actual" = "$expected" ] ||
    fail "The download does not match its checksum (expected $expected, got $actual). Nothing was installed. Try again later."

mkdir "$work/unpacked"
ditto -x -k "$work/AiNews.zip" "$work/unpacked" || fail "Could not unpack AiNews.zip. Nothing was installed."
cli=$work/unpacked/AiNews.app/Contents/MacOS/ainews
[ -x "$cli" ] || fail "The archive holds no AiNews.app. Nothing was installed."

# The checksum matched: the downloaded ainews puts itself in place.
"$cli" install

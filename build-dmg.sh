#!/bin/bash
# Makes iFence.dmg in the folder build, or in the one you name: open it, drag the app to Applications, done.
# It is for Macs with Apple silicon and with Intel. Needs only the Command Line Tools. SIGN_IDENTITY works as in build-app.sh.
# diskutil can make disk images since macOS 14. Tried only on macOS 27.
set -euo pipefail
unset CDPATH GREP_OPTIONS   # from the settings of a shell: they would change what cd and grep do here
folder="${1:-$(dirname "$0")/build}"
mkdir -p "$folder"
folder="$(cd "$folder" && pwd)"
cd "$(dirname "$0")"

# Made on the side, so that a failed build leaves a disk image that is there already as it is.
temp="$(mktemp -d "${TMPDIR:-/tmp}/ifence.XXXXXX")"
disk="$temp/disk"
trap 'trap "" INT HUP TERM; diskutil eject force "$disk" > /dev/null 2>&1 || true; rm -rf "$temp"' EXIT
trap 'trap "" INT HUP TERM; exit 130' INT HUP TERM
# Control-C and closing the window wait for diskutil. Cut short, it can leave a disk behind that nobody sees.
diskutil() { (trap '' INT HUP TERM; set -m; command diskutil "$@" & wait $!); }
quietly() { "$@" > "$temp/log" 2>&1 || { cat "$temp/log" >&2; exit 1; }; }

echo "Building iFence for Apple silicon and Intel. The first time, this takes a minute or two."
quietly ./build-app.sh "$temp" --arch arm64 --arch x86_64
quietly swiftc -o "$temp/background" installer/background.swift

# An empty disk, filled and then compressed. Made from a folder, the disk image would lose its icon or the layout of its window.
quietly diskutil image create blank --size 100m --volumeName iFence "$temp/disk.dmg"
mkdir "$disk"   # macOS 26 does not make it
quietly diskutil image attach --nobrowse --mountPoint "$disk" "$temp/disk.dmg"
cp -R "$temp/iFence.app" "$disk/"
ln -s /Applications "$disk/Applications"
mkdir "$disk/.background"
"$temp/background" "$disk/.background/background.tiff"
# What Finder remembers of a window: its size, the places of the icons and the picture behind them.
# It finds them by the names of the disk, the app and the picture, so those have to stay as they are.
/bin/cp -X installer/window-layout "$disk/.DS_Store"
# The icon of the disk, and the mark that tells Finder to look for it.
/bin/cp -X Icon/AppIcon.icns "$disk/.VolumeIcon.icns"
/usr/bin/xattr -wx com.apple.FinderInfo 0000000000000000040000000000000000000000000000000000000000000000 "$disk"
# macOS can still be busy looking through the new files.
for _ in {1..15}; do diskutil eject "$disk" > /dev/null 2>&1 && break; sleep 2; done
[ ! -e "$disk/iFence.app" ] || { echo "macOS does not let go of the new disk image. Run this script again." >&2; exit 1; }
quietly diskutil image create from --format ULFO "$temp/disk.dmg" "$temp/iFence.dmg"
mv -f "$temp/iFence.dmg" "$folder/"

echo
echo "Made $folder/iFence.dmg"
echo "To install, open it and drag iFence to Applications: open \"$folder/iFence.dmg\""

#!/bin/bash
# Builds iFence.app into the folder build, or into the one you name. Needs only the Command Line Tools.
# Whatever follows the folder goes to swift build. build-dmg.sh makes the disk image to install from.
# Signs it ad hoc. With a certificate of your own, a rebuilt app counts as the same app: SIGN_IDENTITY="My Certificate" ./build-app.sh
set -euo pipefail
unset CDPATH GREP_OPTIONS   # from the settings of a shell: they would change what cd and grep do here
folder="${1:-$(dirname "$0")/build}"
shift || true
mkdir -p "$folder"
folder="$(cd "$folder" && pwd)"
cd "$(dirname "$0")"

# Newer versions of Swift forget to write down the SDK. Without it, macOS takes the app for one from the days of macOS 13: no Liquid
# Glass in its windows, and no small words in its menu.
for product in FenceApp FinderAction ifence; do
    swift build -c release --product $product -Xlinker -platform_version -Xlinker macos -Xlinker 13.0 -Xlinker "$(xcrun --show-sdk-version)" "$@"
done
programs="$(swift build -c release --product FenceApp "$@" --show-bin-path)"

# Made on the side, so that a failed build leaves an app that is there already as it is.
temp="$(mktemp -d "${TMPDIR:-/tmp}/ifence.XXXXXX")"
trap 'trap "" INT HUP TERM; rm -rf "$temp"' EXIT
app="$temp/iFence.app"
action="$app/Contents/PlugIns/QuickAction.appex"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources" "$action/Contents/MacOS" "$action/Contents/Resources"
cp "$programs/FenceApp" "$app/Contents/MacOS/iFence"
cp "$programs/FinderAction" "$action/Contents/MacOS/"
cp "$programs/ifence" "$app/Contents/Helpers/"   # Settings puts a link to it into ~/.local/bin
strip -S "$app/Contents/MacOS/iFence" "$app/Contents/Helpers/ifence" "$action/Contents/MacOS/FinderAction"   # the debugging information holds the path of this folder, and so your account name
/bin/cp -X Icon/Assets.car Icon/AppIcon.icns LICENSE installer/_ifence "$app/Contents/Resources/"   # without attributes from iCloud, which codesign refuses
/bin/cp -X Icon/FinderAction/Assets.car "$action/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>local.ifence</string>
	<key>CFBundleName</key><string>iFence</string>
	<key>CFBundleExecutable</key><string>iFence</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleIconName</key><string>AppIcon</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
	<key>LSUIElement</key><true/>
	<key>NSFileProviderDomainUsageDescription</key>
	<string>iFence looks through the folders that you choose. Nothing leaves iCloud before you have said yes to it.</string>
	<key>NSDesktopFolderUsageDescription</key>
	<string>iFence looks at your Desktop only if you choose something on it.</string>
	<key>NSDocumentsFolderUsageDescription</key>
	<string>iFence looks at your Documents only if you choose something in there.</string>
	<!-- Without this, macOS does not let the Quick Action below hand a folder to the app. The rank keeps the app out of "Open With".
	     The last key means that the app would do the download: without it, Finder downloads a folder that is dropped on the app. -->
	<key>CFBundleDocumentTypes</key>
	<array>
		<dict>
			<key>CFBundleTypeName</key><string>Folder</string>
			<key>CFBundleTypeRole</key><string>Viewer</string>
			<key>LSHandlerRank</key><string>None</string>
			<key>LSItemContentTypes</key><array><string>public.folder</string></array>
			<key>NSDownloadsUbiquitousContents</key><true/>
		</dict>
	</array>
</dict>
</plist>
PLIST

# The Quick Action in Finder: a small program of its own in the app, which macOS runs only in its sandbox.
cat > "$action/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>local.ifence.finder</string>
	<key>CFBundleName</key><string>FinderAction</string>
	<key>CFBundleDisplayName</key><string>Keep Out of iCloud…</string>
	<key>CFBundleExecutable</key><string>FinderAction</string>
	<key>CFBundlePackageType</key><string>XPC!</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
	<key>NSExtension</key>
	<dict>
		<key>NSExtensionPointIdentifier</key><string>com.apple.services</string>
		<key>NSExtensionPrincipalClass</key><string>FinderAction</string>
		<key>NSExtensionAttributes</key>
		<dict>
			<key>NSExtensionServiceAllowsFinderPreviewItem</key><true/>
			<key>NSExtensionServiceFinderPreviewIconName</key><string>FinderAction</string>
			<!-- What the menu says. The name above stands in System Settings, and Finder can know an older one until it is started again. -->
			<key>NSExtensionServiceFinderPreviewLabel</key><string>Keep Out of iCloud…</string>
			<!-- Never Editor: Finder would then remove what the program does not give back, and that is the folder. -->
			<key>NSExtensionServiceRoleType</key><string>NSExtensionServiceRoleTypeViewer</string>
			<!-- For folders and nothing else. Apps and other packages are none. -->
			<key>NSExtensionActivationRule</key>
			<string>SUBQUERY(extensionItems, $item, $item.attachments.@count > 0 AND SUBQUERY($item.attachments, $selected, ANY $selected.registeredTypeIdentifiers UTI-CONFORMS-TO "public.folder").@count == $item.attachments.@count).@count == 1</string>
		</dict>
	</dict>
</dict>
</plist>
PLIST
cat > "$temp/sandbox.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.app-sandbox</key><true/>
	<key>com.apple.security.files.user-selected.read-only</key><true/>
</dict>
</plist>
PLIST

# A release has the number of its tag, see .github/workflows/release.yml.
for list in "$app/Contents/Info.plist" "$action/Contents/Info.plist"; do for key in CFBundleShortVersionString CFBundleVersion; do
    plutil -replace $key -string "${FENCE_VERSION:-1.0}" "$list"
done; done
plutil -lint -s "$app/Contents/Info.plist" "$action/Contents/Info.plist" "$temp/sandbox.plist"
codesign --force --sign "${SIGN_IDENTITY:--}" --entitlements "$temp/sandbox.plist" "$action"   # these two first, because the app is signed with everything in it
codesign --force --sign "${SIGN_IDENTITY:--}" "$app/Contents/Helpers/ifence"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict --deep "$app"
rm -rf "$folder/iFence.app"
mv "$app" "$folder"

echo
echo "Built $folder/iFence.app"
echo "To keep it, drag it into Applications before you add folders or turn on Open at login."
echo "To open it: open \"$folder/iFence.app\""

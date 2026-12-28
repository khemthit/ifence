#!/bin/bash
# Runs every automated test. Needs only the Command Line Tools, works in temporary folders, shows no window and touches
# neither iCloud nor your settings.
set -euo pipefail
unset CDPATH GREP_OPTIONS   # from the settings of a shell: they would change what cd and grep do here
umask 022   # zsh leaves out folders that others can write to
cd "$(dirname "$0")"
temp="$(mktemp -d)"
trap 'trap "" INT HUP TERM; diskutil eject force "$temp/disk" > /dev/null 2>&1 || true; rm -rf "$temp"' EXIT
trap 'trap "" INT HUP TERM; exit 130' INT HUP TERM
diskutil() { (trap '' INT HUP TERM; set -m; command diskutil "$@" & wait $!); }
fail() { echo "FAILED: $*" >&2; exit 1; }
has() { grep -qE -- "$1" <<< "$2"; }   # not behind a pipe: grep -q leaves early, and the program before it would count as failed
quietly() { "$@" > "$temp/log" 2>&1 || { cat "$temp/log" >&2; fail "$*"; }; }

echo "== Promises about the source"
absent() { if grep -rnE "$1" "${@:3}" || [ $? != 1 ]; then fail "$2"; fi; }
absent '(^|[^A-Za-z_.]|Swift\.|Darwin\.|Foundation\.)(print|debugPrint|dump|printf|puts|fputs|NSLog|_?exit|abort|fatalError|preconditionFailure|readLine)\(|FileHandle\.standard' \
    "FenceCore must not print, end the program or ask" Sources/FenceCore
absent '\.gitignore["\\]' "nothing may read .gitignore" Sources
absent 'https?://|URLSession|NSURLConnection|import (Network|WebKit|CloudKit)|CFSocket|NWConnection|getaddrinfo\(|socket\(' "nothing may use the network" Sources
absent 'hasPrefix\((.*"/"|"!")|split\(separator: "/"|separatedBy: "/"' "use overlap, names(of:below:), pieces(of:) and isException, or names that begin with a Thai vowel are missed" Sources
absent '\.package\(' "no other packages" Package.swift
has '\.macOS\(\.v13\)' "$(cat Package.swift)" || fail "Package.swift builds for another macOS than the 13.0 in build-app.sh"
has 'canDownloadUbiquitousContents = false' "$(cat Sources/FenceApp/Windows.swift)" || fail "choosing a folder must not download it"

echo "== Tests"
swift test

echo "== App bundle"
(cd "$temp" && FENCE_VERSION=9.8.7 quietly "$OLDPWD/build-app.sh" .)   # the folder belongs to whoever calls
cp "$temp/log" "$temp/built"
app="$temp/iFence.app"
holds() { [ "$(plutil -extract "${2%%=*}" raw "$1/Contents/Info.plist")" = "${2#*=}" ] || fail "Info.plist of ${1##*/}: $2"; }
for setting in CFBundleIdentifier=local.ifence CFBundleExecutable=iFence LSMinimumSystemVersion=13.0 LSUIElement=true \
    CFBundleIconName=AppIcon CFBundleIconFile=AppIcon CFBundleDocumentTypes.0.LSItemContentTypes.0=public.folder \
    CFBundleDocumentTypes.0.CFBundleTypeRole=Viewer CFBundleDocumentTypes.0.LSHandlerRank=None CFBundleDocumentTypes.0.NSDownloadsUbiquitousContents=true; do   # the last four: Finder hands over folders, and downloads none
    holds "$app" "$setting"
done
for folder in FileProviderDomain DesktopFolder DocumentsFolder; do   # what macOS shows when it asks the user for access
    has '^iFence looks' "$(plutil -extract "NS${folder}UsageDescription" raw "$app/Contents/Info.plist")" || fail "Info.plist: no reason for $folder"
done
for file in Icon/Assets.car Icon/AppIcon.icns LICENSE installer/_ifence; do
    cmp -s "$file" "$app/Contents/Resources/${file##*/}" || fail "the app has no ${file##*/}"
done
has '"Name" : "AppIcon"' "$(assetutil --info "$app/Contents/Resources/Assets.car")" || fail "Info.plist names an icon that is not there"
quietly codesign --verify --strict --deep "$app"   # the compiler alone signs only the programs in it
[ -n "${SIGN_IDENTITY:-}" ] || has '^Signature=adhoc$' "$(codesign -dv "$app" 2>&1)" || fail "the app is not signed ad hoc"
has app-sandbox "$(codesign -d --entitlements - "$app" 2>&1)" && fail "the app must not be sandboxed"
programs=(MacOS/iFence Helpers/ifence PlugIns/QuickAction.appex/Contents/MacOS/FinderAction)
for program in "${programs[@]}"; do
    libraries="$(otool -L "$app/Contents/$program" | tail -n +2)"
    grep -vE '^[[:space:]]+(/System/Library|/usr/lib)/' <<< "$libraries" && fail "$program needs a library that macOS does not have"
done
ln -s "$app/Contents/Helpers/ifence" "$temp/linked"   # as Settings does it
has '^usage: ifence' "$("$temp/linked" --help)" || fail "the command line tool in the app does not run"
has "Built $(cd "$temp" && pwd)/iFence.app" "$(cat "$temp/built")" || fail "build-app.sh does not say where the app is"
SIGN_IDENTITY="no such certificate" ./build-app.sh "$temp" > "$temp/log" 2>&1 && fail "build-app.sh goes on without the certificate"
quietly codesign --verify --strict --deep "$app"   # still the one from before

echo "== Quick Action in Finder"
action="$app/Contents/PlugIns/QuickAction.appex" attributes=NSExtension.NSExtensionAttributes
# With another role than Viewer, Finder takes away what the program does not give back, and that is the folder of the user.
for setting in CFBundleIdentifier=local.ifence.finder CFBundleExecutable=FinderAction 'CFBundlePackageType=XPC!' LSMinimumSystemVersion=13.0 \
    'CFBundleDisplayName=Keep Out of iCloud…' NSExtension.NSExtensionPointIdentifier=com.apple.services NSExtension.NSExtensionPrincipalClass=FinderAction \
    $attributes.NSExtensionServiceRoleType=NSExtensionServiceRoleTypeViewer $attributes.NSExtensionServiceAllowsFinderPreviewItem=true \
    $attributes.NSExtensionServiceFinderPreviewIconName=FinderAction "$attributes.NSExtensionServiceFinderPreviewLabel=Keep Out of iCloud…"; do
    holds "$action" "$setting"
done
for bundle in "$app" "$action"; do for key in CFBundleShortVersionString CFBundleVersion; do
    holds "$bundle" $key=9.8.7   # so a release has the number of its tag
done; done
cmp -s Icon/FinderAction/Assets.car "$action/Contents/Resources/Assets.car" || fail "the Quick Action has no picture"
has '"Name" : "FinderAction"' "$(assetutil --info "$action/Contents/Resources/Assets.car")" || fail "the Quick Action names a picture that is not there"
symbols="$(nm "$action/Contents/MacOS/FinderAction")"
has ' _OBJC_CLASS_\$_FinderAction$' "$symbols" || fail "Info.plist names a class that is not in the Quick Action"
has ' U _NSExtensionMain$' "$symbols" || fail "the Quick Action does not start as an extension"
[ "$(codesign -d --entitlements - --xml "$action" 2> /dev/null | plutil -extract 'com\.apple\.security\.app-sandbox' raw -)" = true ] || fail "macOS runs a Quick Action only in a sandbox"
rule="$(plutil -extract $attributes.NSExtensionActivationRule raw "$action/Contents/Info.plist")"
offered() { osascript -l JavaScript -e 'function run([rule, ...types]) {   // for a selection of such items
    const selection = { extensionItems: [{ attachments: types.map(type => ({ registeredTypeIdentifiers: [type] })) }] }
    return $.NSPredicate.predicateWithFormatArgumentArray(rule, $([])).evaluateWithObject($(selection)) }' "$rule" "$@"; }
for types in public.folder "public.folder public.folder"; do
    [ "$(offered $types)" = true ] || fail "Finder does not offer the Quick Action for $types"
done
for types in "" public.plain-text com.apple.application-bundle com.apple.package public.symlink "public.folder public.plain-text"; do
    [ "$(offered $types)" = false ] || fail "Finder offers the Quick Action for ${types:-nothing}"
done

echo "== Disk image"
mkdir "$temp/work" "$temp/disk"
make_image() { TMPDIR="$temp/work" FENCE_VERSION=9.8.7 ./build-dmg.sh "$temp"; }
quietly make_image
has "Made $(cd "$temp" && pwd)/iFence.dmg" "$(cat "$temp/log")" || fail "build-dmg.sh does not say where the disk image is"
quietly diskutil image attach --nobrowse --mountPoint "$temp/disk" "$temp/iFence.dmg"
touch "$temp/disk/new" 2> /dev/null && fail "the disk image can be changed, and the app in it does not see that it has to be dragged"
app="$temp/disk/iFence.app"
holds "$app" CFBundleShortVersionString=9.8.7   # as release.yml sets it
quietly codesign --verify --strict --deep --all-architectures "$app"
for program in "${programs[@]}"; do for processor in arm64 x86_64; do
    made="$(vtool -arch "$processor" -show-build "$app/Contents/$program")"
    has 'minos 13\.0' "$made" || fail "$program does not run on $processor with macOS 13"
    has "sdk $(xcrun --show-sdk-version | sed 's/\./\\./g')\$" "$made" || fail "on $processor, macOS takes $program for an old one. The app has no Liquid Glass then, and no small words in its menu"
done; done
[ "$(readlink "$temp/disk/Applications")" = /Applications ] || fail "the disk image has no link to Applications"
# Finder finds the picture and the places of the icons by these names. With a record pBBk, it leaves out the picture since macOS 26.2.
[ "$(diskutil info -plist "$temp/disk" 2> /dev/null | plutil -extract VolumeName raw -)" = iFence ] || fail "the disk has another name"
layout="$(LC_ALL=C tr -d '\0' < "$temp/disk/.DS_Store")"
for name in /Volumes/iFence /.background/background.tiff iFence.app Applications; do
    LC_ALL=C has "$name" "$layout" || fail "the window of the disk image does not know $name"
done
LC_ALL=C has pBBk "$layout" && fail "the window of the disk image has a record that hides the picture"
[ "$(tiffutil -info "$temp/disk/.background/background.tiff" 2>&1 | awk '/Image Width/ { printf "%s ", $3 }')" = "600 1200 " ] || fail "the disk image has no picture, or none for Retina screens"
cmp -s Icon/AppIcon.icns "$temp/disk/.VolumeIcon.icns" || fail "the disk image has no icon"
has '^00 00 00 00 00 00 00 00 04' "$(/usr/bin/xattr -px com.apple.FinderInfo "$temp/disk")" || fail "Finder does not look for the icon of the disk image"
grep -rqaF local.ifence "$temp/disk" || fail "searching the disk image does not work"
LC_ALL=C grep -rlaF -e "$HOME/" -e "$PWD" "$temp/disk" && fail "the disk image gives away where it was made"
quietly diskutil eject force "$temp/disk"   # macOS can still be busy looking through the new files
cp "$temp/iFence.dmg" "$temp/before.dmg"
SIGN_IDENTITY="no such certificate" make_image > "$temp/log" 2>&1 && fail "build-dmg.sh goes on without the certificate"
mkdir "$temp/broken"
ln -s /usr/bin/false "$temp/broken/ln"
PATH="$temp/broken:$PATH" make_image > "$temp/log" 2>&1 && fail "build-dmg.sh goes on after an error"   # at this one, the disk is attached
rm "$temp/broken/ln"
printf '#!/bin/sh\n[ "$2" != attach ] && exec /usr/sbin/diskutil "$@"\n' > "$temp/broken/diskutil"
chmod +x "$temp/broken/diskutil"
PATH="$temp/broken:$PATH" make_image > "$temp/log" 2>&1 && fail "build-dmg.sh goes on without the new disk"
cmp -s "$temp/iFence.dmg" "$temp/before.dmg" || fail "a failure of build-dmg.sh costs the disk image that was there"
[ -z "$(find "$temp/work" -maxdepth 1 -name 'ifence.*')" ] || fail "build-dmg.sh leaves its temporary folder behind"
mount | grep -F "$temp/" && fail "build-dmg.sh leaves the disk image mounted"

echo "== Install script"
home="$temp/home folder"
mkdir "$home"
install() { env -u ZDOTDIR HOME="$home" SHELL="$1" PATH="$2" HOMEBREW_PREFIX="${3:-}" ./install.sh 2>&1; }   # never into the Homebrew of this Mac
tab() { env -i TERM=dumb HOME="$home" PATH="$home/.local/bin:$PATH" zsh -f -s -- "$1" <<'END'   # what a new zsh shows after "ifence " and Tab, with that line in its settings
zmodload zsh/zpty zsh/zselect
zpty shell zsh -f
zpty -w shell "stty cols 200; $1"
zpty -wn shell $'ifence \t\t'
repeat 200; do zselect -t 5; while zpty -r -t shell part; do seen+=$part; done; [[ $seen == *withdraw* ]] && break; done
print -r -- $seen
END
}
output="$(install /bin/zsh "$PATH")" || fail "install.sh: $output"
has 'export PATH="\$HOME/.local/bin:\$PATH"' "$output" || fail "install.sh does not explain PATH: $output"
seen="$(tab "$(grep compdef <<< "$output")")"
for command in init check apply watch undo; do has "^$command +-- [a-z]" "$seen" || fail "Tab does not offer ifence $command, with the line that install.sh names: $output $seen"; done
for shell in 'zsh=~/.zshrc' 'bash=~/.bash_profile' 'fish=~/.config/fish/config.fish'; do
    has "at the end of ${shell#*=}:" "$(install "/bin/${shell%%=*}" "$PATH")" || fail "install.sh names the wrong file for $shell"
done
echo 'ZDOTDIR=~/settings' > "$home/.zshenv"
touch "$home/.bash_login"
has 'at the end of ~/settings/\.zshrc:' "$(install /bin/zsh "$PATH")" || fail "install.sh does not know where zsh reads its settings"
has 'at the end of ~/\.bash_login:' "$(install /bin/bash "$PATH")" || fail "install.sh names a file that keeps bash from reading the one that is there"
rm "$home/.zshenv" "$home/.bash_login"
has '^usage: ifence' "$("$home/.local/bin/ifence" --help)" || fail "the installed program does not run"
[ "$(find "$home" -maxdepth 1 -name '.*rc' -o -maxdepth 1 -name '.*profile')" = "" ] || fail "install.sh changed the settings of a shell"
has 'zshrc|export|compdef' "$(install /bin/tcsh "$PATH")" && fail "install.sh sends every shell to the settings of zsh"
output="$(install /bin/zsh "$home/.local/bin/:$PATH")" || fail "installing again: $output"
has 'does not look|starts' "$output" && fail "install.sh explains PATH without need: $output"
has compdef "$output" && fail "install.sh explains Tab again: $output"
functions=share/zsh/site-functions
mkdir -p "$temp/brew/$functions"
output="$(install /bin/zsh "$home/.local/bin:$PATH" "$temp/brew")" || fail "installing with Homebrew: $output"
cmp -s "$temp/brew/$functions/_ifence" "$home/.local/$functions/_ifence" || fail "install.sh does not use the folder of Homebrew"
rm "$home/.local/$functions/_ifence"   # or a line that names this one would seem right
for line in "$(grep compdef <<< "$output")" "fpath=($temp/brew/$functions \$fpath); autoload -Uz compinit; compinit -i"; do   # the second one: only the file itself says what it completes
    seen="$(tab "$line")"
    has '^check +-- [a-z]' "$seen" || fail "Tab does not offer the commands of ifence with the folder of Homebrew and this line: $line $seen"
done
echo "another program" > "$temp/another"
ln -sf "$temp/another" "$temp/brew/$functions/_ifence"
install /bin/zsh "$PATH" "$temp/brew" > "$temp/log" || fail "another program with the same name keeps install.sh from its work"
[ "$(cat "$temp/another")" = "another program" ] || fail "install.sh changed the completion of another program"
echo "another program" > "$home/.local/bin/ifence"
install /bin/zsh "$PATH" > "$temp/log" && fail "install.sh replaces another program"
[ "$(cat "$home/.local/bin/ifence")" = "another program" ] || fail "install.sh changed another program"

echo
echo "All tests passed."

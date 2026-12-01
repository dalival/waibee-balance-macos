#!/bin/sh
set -eu
cd "$(dirname "$0")"

mode=${1:-}
case "$#:$mode" in
    0:|1:--dmg) output="$PWD/build" ;;
    1:--install) output="$HOME/Applications" ;;
    *) echo "Usage: ./build.sh [--install|--dmg]" >&2; exit 2 ;;
esac

mkdir -p "$output"
app="$output/Waibee Balance.app"
if [ "$mode" != "--dmg" ] && [ -e "$app" ]; then
    identifier=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$app/Contents/Info.plist")
    [ "$identifier" = "local.egor.WaibeeBalance" ] || { echo "Another app occupies $app" >&2; exit 1; }
fi

stage=$(mktemp -d "$output/.WaibeeBalance.XXXXXXXX")
mounted=
cleanup() {
    if [ -n "$mounted" ]; then hdiutil detach -quiet "$mounted" || return 1; fi
    rm -rf "$stage"
}
trap cleanup EXIT
bundle="$stage/Waibee Balance.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Info.plist "$bundle/Contents/Info.plist"
cp Resources/Waibee.icns "$bundle/Contents/Resources/"
binary="$bundle/Contents/MacOS/WaibeeBalance"
compile() {
    xcrun swiftc -Osize -whole-module-optimization -target "$1-apple-macosx13.0" Sources/*.swift -o "$2"
    /usr/bin/strip -x "$2"
}
if [ "$mode" = "--dmg" ]; then
    compile arm64 "$stage/arm64"
    compile x86_64 "$stage/x86_64"
    xcrun lipo -create "$stage/arm64" "$stage/x86_64" -output "$binary"
else
    compile "$(uname -m)" "$binary"
fi
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict --all-architectures "$bundle"
if [ "$mode" = "--dmg" ]; then
    version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)
    dmg="$output/Waibee Balance $version.dmg"
    image="$stage/image"
    mkdir "$image"
    mv "$bundle" "$image/"
    ln -s /Applications "$image/Applications"
    cp Packaging/FinderLayout "$image/.DS_Store"
    cp Resources/Waibee.icns "$image/.VolumeIcon.icns"
    hdiutil create -quiet -fs HFS+ -format UDRW -volname "Waibee Balance" -srcfolder "$image" "$stage/writable.dmg"
    mkdir "$stage/mount"
    hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$stage/mount" "$stage/writable.dmg"
    mounted="$stage/mount"
    xcrun SetFile -a C "$mounted"
    hdiutil detach -quiet "$mounted"
    mounted=
    hdiutil convert -quiet -format UDZO -o "$stage/release.dmg" "$stage/writable.dmg"
    hdiutil verify -quiet "$stage/release.dmg"
    mv -f "$stage/release.dmg" "$dmg"
    echo "$dmg"
    exit 0
fi
if [ -e "$app" ]; then
    # Both bundles are on the same volume. A running instance keeps its original executable.
    xcrun swift - "$bundle" "$app" <<'SWIFT'
import Darwin
if renamex_np(CommandLine.arguments[1], CommandLine.arguments[2], UInt32(RENAME_SWAP)) != 0 {
    perror("Replacing Waibee Balance")
    exit(1)
}
SWIFT
else
    mv "$bundle" "$app"
fi
/usr/bin/codesign --verify --strict "$app"
echo "$app"

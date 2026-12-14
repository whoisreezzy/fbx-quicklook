#!/bin/zsh
# ./build.sh           build and install into ~/Applications
# ./build.sh dmg       build the installer disk image, without installing
# ./build.sh test F... render the given .fbx files to build/*.png
set -euo pipefail
cd "${0:A:h}"
mkdir -p build
cc=(xcrun clang -O2 -mmacosx-version-min=13.0 -arch arm64 -arch x86_64)
[[ build/ufbx.o -nt vendor/ufbx/ufbx.c ]] || $cc -c vendor/ufbx/ufbx.c -o build/ufbx.o
cc+=(-fobjc-arc -Wall -framework Cocoa -framework SceneKit)

if [[ ${1:-} == test ]]; then
    $cc test.m build/ufbx.o -o build/test
    exec build/test build "${@:2}"
fi

app="build/FBX Quick Look.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp App-Info.plist "$app/Contents/Info.plist"
$cc main.m -o "$app/Contents/MacOS/FBXQuickLook"

extension() { # name, class, framework
    local ext="$app/Contents/PlugIns/FBX$1.appex"
    mkdir -p "$ext/Contents/MacOS"
    cp "$1-Info.plist" "$ext/Contents/Info.plist"
    $cc -fapplication-extension -framework "$3" -e _NSExtensionMain \
        "$2.m" FBXScene.m build/ufbx.o -o "$ext/Contents/MacOS/FBX$1"
    codesign -f -s - --entitlements Extension.entitlements "$ext"
}
extension Preview PreviewViewController Quartz
extension Thumbnail ThumbnailProvider QuickLookThumbnailing
codesign -f -s - "$app"

if [[ ${1:-} == dmg ]]; then
    rm -rf build/dmg
    mkdir build/dmg
    mv "$app" build/dmg/
    ln -s /Applications build/dmg/Applications
    hdiutil create -quiet -ov -volname "FBX Quick Look" -srcfolder build/dmg -format UDZO build/FBX-Quick-Look.dmg
    rm -rf build/dmg # a second copy of the app would register its own extensions
    echo "Built: build/FBX-Quick-Look.dmg"
    exit
fi

dest="$HOME/Applications/FBX Quick Look.app"
mkdir -p "$HOME/Applications"
rm -rf "$dest"
mv "$app" "$dest"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest"
pluginkit -a "$dest"/Contents/PlugIns/*.appex
qlmanage -r >/dev/null 2>&1
qlmanage -r cache >/dev/null 2>&1 # drop thumbnails made by the previous build
echo "Installed: $dest"

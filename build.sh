#!/bin/zsh
# ./build.sh           build and install into ~/Applications
# ./build.sh dmg       build the installer disk image, without installing
# ./build.sh test F... render the given .fbx files to build/*.png
set -euo pipefail
cd "${0:A:h}"
mkdir -p build
archs=(arm64 x86_64)
for arch in $archs; do
    [[ build/ufbx-$arch.o -nt vendor/ufbx/ufbx.c ]] ||
        xcrun clang -O2 -arch $arch -mmacosx-version-min=13.0 -c vendor/ufbx/ufbx.c -o build/ufbx-$arch.o
done

swift() { # output, swiftc arguments...: one binary for Apple silicon and Intel
    local out=$1 arch
    shift
    for arch in $archs; do
        xcrun swiftc -O -swift-version 5 -target $arch-apple-macos13.0 -import-objc-header vendor/ufbx/ufbx.h \
            -Xlinker -dead_strip "$@" build/ufbx-$arch.o -o build/$arch.bin
    done
    lipo -create build/${^archs}.bin -output "$out"
    rm build/${^archs}.bin
}

if [[ ${1:-} == test ]]; then
    archs=($(uname -m)) # one architecture is enough to test
    swift build/test Sources/Test/main.swift Sources/FBXScene.swift
    exec build/test build "${@:2}"
fi

app="build/FBX Quick Look.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp App-Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources"
cp AppIcon.icns "$app/Contents/Resources/"
swift "$app/Contents/MacOS/FBXQuickLook" Sources/App/main.swift

extension() { # name, source
    local ext="$app/Contents/PlugIns/FBX$1.appex"
    mkdir -p "$ext/Contents/MacOS"
    cp "$1-Info.plist" "$ext/Contents/Info.plist"
    swift "$ext/Contents/MacOS/FBX$1" -parse-as-library -application-extension -Xlinker -e -Xlinker _NSExtensionMain \
        "$2" Sources/FBXScene.swift
    codesign -f -s - --entitlements Extension.entitlements "$ext"
}
extension Preview Sources/Preview/PreviewViewController.swift
extension Thumbnail Sources/Thumbnail/ThumbnailProvider.swift
codesign -f -s - "$app"

if [[ ${1:-} == dmg ]]; then
    rm -rf build/dmg
    mkdir build/dmg
    mv "$app" build/dmg/
    ln -s /Applications build/dmg/Applications
    cp AppIcon.icns build/dmg/.VolumeIcon.icns
    # The disk's own icon needs a flag on the volume root, which only a mounted read-write image can take.
    hdiutil create -quiet -ov -volname "FBX Quick Look" -srcfolder build/dmg -format UDRW build/rw.dmg
    mnt=build/mnt
    hdiutil attach -quiet -nobrowse -mountpoint $mnt build/rw.dmg
    SetFile -a C $mnt
    hdiutil detach -quiet $mnt
    hdiutil convert -quiet -ov build/rw.dmg -format UDZO -o build/FBX-Quick-Look.dmg
    rm build/rw.dmg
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

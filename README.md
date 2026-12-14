# FBX Quick Look

Preview `.fbx` files in macOS Finder: select a file and press Space.

- Interactive 3D preview: drag to rotate, scroll to move, pinch to zoom
- Plays animation in a loop: skeletal, object and blend shape
- Files with only a skeleton (Mixamo "without skin") are drawn as bones
- Physically based materials with soft studio lighting
- Finder thumbnails

## Install

You need Xcode. Built for macOS 13 and later, tested on macOS 15 (Apple silicon).

```bash
git clone https://github.com/whoisreezzy/fbx-quicklook.git
```

```bash
cd fbx-quicklook && ./build.sh
```

This builds `FBX Quick Look.app` and puts it in `~/Applications`. Keep the app there: macOS loads the extensions from inside it. To uninstall, delete the app.

The app is signed ad hoc, so build it on the Mac where you use it. If previews do not appear, check that both FBX extensions are enabled in System Settings → General → Login Items & Extensions → Quick Look.

## Limitations

- Only textures embedded in the `.fbx` are shown. The Quick Look sandbox does not let the extension read files next to it.
- Only the default take plays, with no pause or timeline.
- Skinning uses the 4 strongest bones per vertex, and in-between blend shapes are skipped.
- Metalness is read from PBR materials and Blender exports. Other Phong materials look non-metallic.

## Test

```bash
./build.sh test model.fbx another.fbx
```

Renders each file to `build/*.png`. It fails if a file does not load or renders blank, or if an animated frame differs from the same frame posed by ufbx.

## License

[GPL-3.0](LICENSE). FBX parsing is done by [ufbx](https://github.com/ufbx/ufbx) v0.25.0, included in `vendor/ufbx` under its own [license](vendor/ufbx/LICENSE) (MIT or public domain).

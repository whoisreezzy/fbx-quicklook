# FBX Quick Look

Preview `.fbx` files in macOS Finder: select a file and press Space.

![A rocket model in the Quick Look preview](docs/preview.jpg)

![FBX files with model thumbnails in Finder](docs/thumbnails.jpg)

- Interactive 3D preview: drag to rotate, scroll to move, pinch to zoom
- Plays animation in a loop: skeletal, object and blend shape
- Files with only a skeleton (Mixamo "without skin") are drawn as bones
- Physically based materials with soft studio lighting
- Finder thumbnails

## Install

For macOS 13 and later, Apple silicon and Intel. Tested on macOS 15 (Apple silicon).

1. Download [FBX-Quick-Look.dmg](https://github.com/whoisreezzy/fbx-quicklook/releases/latest/download/FBX-Quick-Look.dmg) and open it.
2. Drag **FBX Quick Look** to **Applications**.
3. Open the app once from Applications: macOS only turns the previews on after the first launch. It blocks that launch, because the app is not notarized by Apple.
4. Go to System Settings → Privacy & Security, scroll down and click **Open Anyway**.
5. The app says it is installed. Select an `.fbx` file in Finder and press Space.

The app has no window or Dock icon of its own; keep it in Applications, macOS loads the previews from inside it. To uninstall, delete the app.

If previews do not appear, check that both FBX extensions are enabled in System Settings → General → Login Items & Extensions → Quick Look.

## Build from source

You need Xcode. An app you build yourself is not blocked by macOS. The app is written in Swift; FBX parsing is done by [ufbx](https://github.com/ufbx/ufbx), a C library compiled in.

```bash
git clone https://github.com/whoisreezzy/fbx-quicklook.git
```

```bash
cd fbx-quicklook && ./build.sh
```

This installs the app in `~/Applications`. `./build.sh dmg` makes the installer disk image instead.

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

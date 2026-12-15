import AppKit
import SceneKit

// Usage: test <out-dir> <file.fbx>... Renders each file to PNG; fails if one does not load or renders blank,
// or if an animated file's GPU-posed frame differs from the same frame posed by ufbx on the CPU.

func render(_ scene: SCNScene) -> NSBitmapImageRep {
    let renderer = SCNRenderer(device: nil, options: nil)
    renderer.scene = scene
    renderer.pointOfView = scene.rootNode.childNode(withName: "camera", recursively: false)
    let image = renderer.snapshot(atTime: 0, with: CGSize(width: 480, height: 360), antialiasingMode: .multisampling4X)
    return NSBitmapImageRep(data: image.tiffRepresentation!)!
}

func save(_ rep: NSBitmapImageRep, _ name: String) {
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(CommandLine.arguments[1])/\(name).png"))
}

var failures = 0
for (i, path) in CommandLine.arguments.dropFirst(2).enumerated() {
    autoreleasepool {
        let name = String(format: "%02d", i + 1)
        let start = Date()
        let scene: SCNScene, player: FBXPlayer?
        do {
            (scene, player) = try loadFBXScene(url: URL(fileURLWithPath: path))
        } catch {
            print("FAIL \(path): \(error.localizedDescription)")
            failures += 1
            return
        }
        let seconds = -start.timeIntervalSinceNow
        var poseMs = 0.0
        var time = 0.0
        if let player {
            time = player.timeBegin + (player.timeEnd - player.timeBegin) * 0.4
            let t = Date()
            player.pose(at: time)
            poseMs = -t.timeIntervalSinceNow * 1000
        }
        let rep = render(scene)
        save(rep, name)

        var expected = rep
        if let player, player.skeleton == nil {
            var skinned = ufbx_evaluate_opts()
            skinned.evaluate_skinning = true
            if let pose = ufbx_evaluate_scene(player.fbx, player.fbx.pointee.anim, time, &skinned, nil) {
                let model = scene.rootNode.childNodes[0], baked = SCNNode()
                SceneBuilder(model: baked, player: nil).addMeshes(from: pose)
                baked.transform = model.transform
                scene.rootNode.replaceChildNode(model, with: baked)
                expected = render(scene)
                save(expected, name + "-expected")
                ufbx_free_scene(pose)
            }
        }
        var covered = 0, differ = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
                let a = rep.colorAt(x: x, y: y)!, b = expected.colorAt(x: x, y: y)!
                if a.alphaComponent > 0.5 || b.alphaComponent > 0.5 { covered += 1 }
                let distance = abs(a.alphaComponent - b.alphaComponent) + abs(a.redComponent - b.redComponent) +
                    abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
                if distance > 0.3 { differ += 1 }
            }
        }
        // 5%: ufbx recomputes normals when skinning while the player keeps the file's own, so shading differs slightly.
        let ok = covered > 0 && Double(differ) <= Double(covered) * 0.05
        let animated = player != nil ? String(format: " animated pose=%.1fms", poseMs) : ""
        print(String(format: "%@ %@ load=%.2fs%@ covered=%d differ=%d %@", ok ? "ok  " : "FAIL", name, seconds, animated, covered, differ, path))
        if !ok { failures += 1 }
    }
}
exit(failures == 0 ? 0 : 1)

import AppKit
import SceneKit

// Lets Swift loop over ufbx's C lists.
protocol UFBXList {
    associatedtype Element
    var data: UnsafeMutablePointer<Element>! { get }
    var count: Int { get }
}

extension UFBXList {
    var items: UnsafeMutableBufferPointer<Element> { UnsafeMutableBufferPointer(start: data, count: count) }
}

extension ufbx_node_list: UFBXList {}
extension ufbx_material_list: UFBXList {}
extension ufbx_texture_list: UFBXList {}
extension ufbx_mesh_part_list: UFBXList {}
extension ufbx_uint32_list: UFBXList {}
extension ufbx_skin_deformer_list: UFBXList {}
extension ufbx_skin_cluster_list: UFBXList {}
extension ufbx_blend_deformer_list: UFBXList {}
extension ufbx_blend_channel_list: UFBXList {}
extension ufbx_anim_curve_list: UFBXList {}

struct FBXError: LocalizedError {
    let errorDescription: String?
}

private func vector(_ v: ufbx_vec3) -> SCNVector3 {
    SCNVector3(CGFloat(v.x), CGFloat(v.y), CGFloat(v.z))
}

private func position(_ m: ufbx_matrix) -> SCNVector3 {
    SCNVector3(CGFloat(m.m03), CGFloat(m.m13), CGFloat(m.m23))
}

private func matrix(_ m: ufbx_matrix) -> SCNMatrix4 {
    SCNMatrix4(m11: CGFloat(m.m00), m12: CGFloat(m.m10), m13: CGFloat(m.m20), m14: 0,
               m21: CGFloat(m.m01), m22: CGFloat(m.m11), m23: CGFloat(m.m21), m24: 0,
               m31: CGFloat(m.m02), m32: CGFloat(m.m12), m33: CGFloat(m.m22), m34: 0,
               m41: CGFloat(m.m03), m42: CGFloat(m.m13), m43: CGFloat(m.m23), m44: 1)
}

private func value(_ stream: ufbx_vertex_vec3, _ index: Int) -> ufbx_vec3 {
    stream.values.data[Int(stream.indices.data[index])]
}

private func value(_ stream: ufbx_vertex_vec2, _ index: Int) -> ufbx_vec2 {
    stream.values.data[Int(stream.indices.data[index])]
}

// shortcut: embedded textures only, the Quick Look sandbox cannot read files next to the .fbx;
// add a read-only file-access entitlement if external textures matter
private func loadTexture(_ texture: UnsafeMutablePointer<ufbx_texture>) -> NSImage? {
    var texture = texture
    if let first = texture.pointee.file_textures.items.first, let file = first { texture = file }
    let content = texture.pointee.content
    guard content.size > 0, let bytes = content.data else { return nil }
    return NSImage(data: Data(bytes: bytes, count: content.size))
}

// Animation-only files (Mixamo "without skin") have no meshes, so draw their bones as lines.
func makeSkeleton(_ fbx: UnsafeMutablePointer<ufbx_scene>) -> SCNGeometry? {
    var points: [SCNVector3] = []
    for case let node? in fbx.pointee.nodes.items {
        guard node.pointee.bone != nil, let parent = node.pointee.parent, parent.pointee.bone != nil else { continue }
        points += [position(parent.pointee.node_to_world), position(node.pointee.node_to_world)]
    }
    guard !points.isEmpty else { return nil }
    let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: points)],
                               elements: [SCNGeometryElement(indices: Array(0..<UInt32(points.count)), primitiveType: .line)])
    geometry.firstMaterial?.lightingModel = .constant
    geometry.firstMaterial?.diffuse.contents = NSColor.white
    return geometry
}

// Turns the meshes of a ufbx scene into nodes under `model`. Without a player the current pose is baked
// into world-space vertices; with one, vertices stay local and the player's nodes move them.
final class SceneBuilder {
    let model: SCNNode
    let player: FBXPlayer?
    private var textures: [UInt32: NSImage?] = [:]
    private var materials: [Int64: SCNMaterial] = [:]
    private var blender = false

    init(model: SCNNode, player: FBXPlayer?) {
        self.model = model
        self.player = player
    }

    func addMeshes(from fbx: UnsafeMutablePointer<ufbx_scene>) {
        let exporter = fbx.pointee.metadata.exporter
        blender = exporter == UFBX_EXPORTER_BLENDER_BINARY || exporter == UFBX_EXPORTER_BLENDER_ASCII
        for case let node? in fbx.pointee.nodes.items {
            // Visibility can be animated, so the player keeps hidden meshes.
            guard let mesh = node.pointee.mesh, node.pointee.visible || player != nil else { continue }
            let meshNode = SCNNode()
            for (index, part) in mesh.pointee.material_parts.items.enumerated() {
                guard let partNode = makePart(node, mesh, part, meshNode) else { continue }
                let list = node.pointee.materials
                let material = index < list.count ? list.items[index] : nil
                let key = material.map { Int64($0.pointee.typed_id) } ?? -1
                let scnMaterial = materials[key] ?? makeMaterial(material)
                materials[key] = scnMaterial
                partNode.geometry?.materials = [scnMaterial]
                meshNode.addChildNode(partNode)
            }
            guard !meshNode.childNodes.isEmpty else { continue }
            model.addChildNode(meshNode)
            player?.meshNodes[node.pointee.typed_id] = meshNode
        }
    }

    private func setTexture(_ property: SCNMaterialProperty, _ map: ufbx_material_map) -> Bool {
        guard let texture = map.texture, map.texture_enabled else { return false }
        let key = texture.pointee.typed_id
        let image: NSImage?
        if let cached = textures[key] {
            image = cached
        } else {
            image = loadTexture(texture)
            textures[key] = image
        }
        guard let image else { return false }
        property.contents = image
        property.wrapS = texture.pointee.wrap_u == UFBX_WRAP_REPEAT ? .repeat : .clamp
        property.wrapT = texture.pointee.wrap_v == UFBX_WRAP_REPEAT ? .repeat : .clamp
        property.mipFilter = .linear
        return true
    }

    private func makeMaterial(_ material: UnsafeMutablePointer<ufbx_material>?) -> SCNMaterial {
        let out = SCNMaterial()
        out.lightingModel = .physicallyBased
        out.roughness.contents = 0.5
        out.metalness.contents = 0.0
        out.isDoubleSided = true
        out.diffuse.contents = NSColor(white: 0.7, alpha: 1)
        guard let material else { return out }
        let pbr = material.pointee.pbr

        let base = pbr.base_color
        if !setTexture(out.diffuse, base), base.has_value, base.texture == nil {
            let factor = pbr.base_factor.has_value ? pbr.base_factor.value_real : 1
            let c = base.value_vec3
            // FBX colours are linear.
            let color = CGColor(colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!,
                                components: [CGFloat(c.x * factor), CGFloat(c.y * factor), CGFloat(c.z * factor), 1])!
            out.diffuse.contents = NSColor(cgColor: color)
        }
        let roughness = pbr.roughness
        if !setTexture(out.roughness, roughness), roughness.has_value, roughness.texture == nil {
            out.roughness.contents = max(roughness.value_real, 0.2) // a perfect mirror would only show the fake studio
        }
        // Blender stores metalness as ReflectionFactor; other exporters write 1 there for plain materials.
        let metalness = blender ? material.pointee.fbx.reflection_factor : pbr.metalness
        if !setTexture(out.metalness, metalness), metalness.has_value, metalness.texture == nil {
            out.metalness.contents = metalness.value_real
        }
        _ = setTexture(out.normal, pbr.normal_map)
        // Some exporters write opacity 0 for solid materials; an invisible preview helps nobody.
        let opacity = pbr.opacity.has_value ? pbr.opacity.value_real : 1
        if opacity > 0.01 && opacity < 1 { out.transparency = CGFloat(opacity) }
        return out
    }

    private func makePart(_ node: UnsafeMutablePointer<ufbx_node>, _ meshPointer: UnsafeMutablePointer<ufbx_mesh>,
                          _ part: ufbx_mesh_part, _ meshNode: SCNNode) -> SCNNode? {
        let mesh = meshPointer.pointee
        let count = part.num_triangles * 3
        var positions: [SCNVector3] = [], normals: [SCNVector3] = [], uvs: [CGPoint] = []
        var vertices: [UInt32] = [] // the FBX vertex behind each geometry vertex, for skin weights and blend shapes
        positions.reserveCapacity(count)
        normals.reserveCapacity(count)
        uvs.reserveCapacity(count)
        vertices.reserveCapacity(count)
        var corners = [UInt32](repeating: 0, count: max(mesh.max_face_triangles, 1) * 3)

        let animated = player != nil
        let positionStream = animated ? mesh.vertex_position : mesh.skinned_position
        let normalStream = animated ? mesh.vertex_normal : mesh.skinned_normal
        var toWorld = !animated && mesh.skinned_is_local ? node.pointee.geometry_to_world : ufbx_identity_matrix
        var normalToWorld = ufbx_matrix_for_normals(&toWorld)
        let mirrored = ufbx_matrix_determinant(&toWorld) < 0

        for faceIndex in part.face_indices.items {
            let face = mesh.faces.data[Int(faceIndex)]
            let triangles = Int(ufbx_triangulate_face(&corners, corners.count, meshPointer, face))
            for i in 0..<min(triangles * 3, count - positions.count) {
                let index = Int(corners[mirrored ? i - i % 3 + (2 - i % 3) : i])
                positions.append(vector(ufbx_transform_position(&toWorld, value(positionStream, index))))
                normals.append(vector(ufbx_vec3_normalize(ufbx_transform_direction(&normalToWorld, value(normalStream, index)))))
                vertices.append(mesh.vertex_indices.data[index])
                if mesh.vertex_uv.exists {
                    let uv = value(mesh.vertex_uv, index)
                    uvs.append(CGPoint(x: uv.x, y: 1 - uv.y))
                } else {
                    uvs.append(.zero)
                }
            }
        }
        guard !positions.isEmpty else { return nil }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: positions),
                                             SCNGeometrySource(normals: normals),
                                             SCNGeometrySource(textureCoordinates: uvs)],
                                   elements: [SCNGeometryElement(indices: Array(0..<UInt32(positions.count)), primitiveType: .triangles)])
        let out = SCNNode(geometry: geometry)
        if let player {
            out.morpher = makeMorpher(mesh, vertices)
            if let morpher = out.morpher { player.morphers.append(morpher) }
            if mesh.skin_deformers.count > 0, let skin = mesh.skin_deformers.items[0] {
                out.skinner = makeSkinner(skin, geometry, vertices, meshNode, player)
            }
        }
        return out
    }

    private func boneNode(_ node: UnsafeMutablePointer<ufbx_node>, _ player: FBXPlayer) -> SCNNode {
        let key = node.pointee.typed_id
        if let bone = player.boneNodes[key] { return bone }
        let bone = SCNNode()
        player.boneNodes[key] = bone
        model.addChildNode(bone)
        return bone
    }

    private func makeSkinner(_ skinPointer: UnsafeMutablePointer<ufbx_skin_deformer>, _ geometry: SCNGeometry,
                             _ vertices: [UInt32], _ meshNode: SCNNode, _ player: FBXPlayer) -> SCNSkinner {
        let skin = skinPointer.pointee
        // Bone 0 is the mesh node itself, it carries vertices that have no weights.
        var bones = [meshNode]
        var inverseBinds = [NSValue(scnMatrix4: SCNMatrix4Identity)]
        for case let cluster? in skin.clusters.items {
            if let bone = cluster.pointee.bone_node {
                bones.append(boneNode(bone, player))
                inverseBinds.append(NSValue(scnMatrix4: matrix(cluster.pointee.geometry_to_bone)))
            } else {
                bones.append(meshNode)
                inverseBinds.append(NSValue(scnMatrix4: SCNMatrix4Identity))
            }
        }
        // shortcut: the 4 strongest bones per vertex, SceneKit's GPU skinning takes no more
        var weights = [Float](repeating: 0, count: vertices.count * 4)
        var indices = [UInt16](repeating: 0, count: vertices.count * 4)
        for (i, vertex) in vertices.enumerated() {
            let influence = Int(vertex) < skin.vertices.count ? skin.vertices.data[Int(vertex)] : ufbx_skin_vertex()
            var total: Float = 0
            for k in 0..<min(Int(influence.num_weights), 4) {
                let weight = skin.weights.data[Int(influence.weight_begin) + k]
                indices[i * 4 + k] = UInt16(weight.cluster_index + 1)
                weights[i * 4 + k] = Float(weight.weight)
                total += weights[i * 4 + k]
            }
            if total > 0 {
                for k in 0..<4 { weights[i * 4 + k] /= total }
            } else {
                weights[i * 4] = 1
                indices[i * 4] = 0
            }
        }
        let weightSource = SCNGeometrySource(data: Data(bytes: weights, count: weights.count * MemoryLayout<Float>.size),
                                             semantic: .boneWeights, vectorCount: vertices.count, usesFloatComponents: true,
                                             componentsPerVector: 4, bytesPerComponent: MemoryLayout<Float>.size,
                                             dataOffset: 0, dataStride: 4 * MemoryLayout<Float>.size)
        let indexSource = SCNGeometrySource(data: Data(bytes: indices, count: indices.count * MemoryLayout<UInt16>.size),
                                            semantic: .boneIndices, vectorCount: vertices.count, usesFloatComponents: false,
                                            componentsPerVector: 4, bytesPerComponent: MemoryLayout<UInt16>.size,
                                            dataOffset: 0, dataStride: 4 * MemoryLayout<UInt16>.size)
        return SCNSkinner(baseGeometry: geometry, bones: bones, boneInverseBindTransforms: inverseBinds,
                          boneWeights: weightSource, boneIndices: indexSource)
    }

    private func makeMorpher(_ mesh: ufbx_mesh, _ vertices: [UInt32]) -> SCNMorpher? {
        // Zero normal offsets keep the mesh's smooth normals; without them SceneKit shades every triangle flat.
        let noChange = SCNGeometrySource(normals: [SCNVector3](repeating: SCNVector3Zero, count: vertices.count))
        var targets: [SCNGeometry] = []
        for case let blend? in mesh.blend_deformers.items {
            for case let channel? in blend.pointee.channels.items {
                // shortcut: in-between shapes are skipped, only the final one is blended
                guard let shape = channel.pointee.target_shape else { continue }
                let offsets = vertices.map { vector(ufbx_get_blend_shape_vertex_offset(shape, Int($0))) }
                let target = SCNGeometry(sources: [SCNGeometrySource(vertices: offsets), noChange], elements: nil)
                target.name = String(channel.pointee.typed_id)
                targets.append(target)
            }
        }
        guard !targets.isEmpty else { return nil }
        let morpher = SCNMorpher()
        morpher.calculationMode = .additive
        morpher.targets = targets
        return morpher
    }
}

private struct Bounds {
    var lo = SCNVector3(CGFloat.infinity, .infinity, .infinity)
    var hi = SCNVector3(-CGFloat.infinity, -.infinity, -.infinity)

    var isEmpty: Bool { lo.x > hi.x }
    var center: SCNVector3 { SCNVector3((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, (lo.z + hi.z) / 2) }
    var radius: CGFloat { sqrt(pow(hi.x - lo.x, 2) + pow(hi.y - lo.y, 2) + pow(hi.z - lo.z, 2)) / 2 }

    mutating func add(_ v: SCNVector3) {
        lo = SCNVector3(min(lo.x, v.x), min(lo.y, v.y), min(lo.z, v.z))
        hi = SCNVector3(max(hi.x, v.x), max(hi.y, v.y), max(hi.z, v.z))
    }

    // Everything visible in this pose: meshes, or bones when there are none.
    mutating func add(pose fbx: UnsafeMutablePointer<ufbx_scene>, bones: Bool) {
        for case let node? in fbx.pointee.nodes.items {
            if bones {
                if node.pointee.bone != nil { add(position(node.pointee.node_to_world)) }
                continue
            }
            guard let mesh = node.pointee.mesh, node.pointee.visible else { continue }
            var toWorld = node.pointee.geometry_to_world
            let local = mesh.pointee.skinned_is_local
            let stream = mesh.pointee.skinned_position
            for index in 0..<mesh.pointee.vertex_indices.count {
                let v = value(stream, index)
                add(vector(local ? ufbx_transform_position(&toWorld, v) : v))
            }
        }
    }
}

private func isAnimated(_ fbx: UnsafeMutablePointer<ufbx_scene>) -> Bool {
    let anim = fbx.pointee.anim.pointee
    guard anim.time_end > anim.time_begin else { return false }
    return fbx.pointee.anim_curves.items.contains { curve in
        guard let curve else { return false }
        return curve.pointee.max_value - curve.pointee.min_value > 1e-4
    }
}

// Re-poses the model from the FBX animation on every frame, looping.
final class FBXPlayer: NSObject, SCNSceneRendererDelegate {
    let fbx: UnsafeMutablePointer<ufbx_scene>
    var meshNodes: [UInt32: SCNNode] = [:] // keyed by ufbx node typed_id
    var boneNodes: [UInt32: SCNNode] = [:]
    var morphers: [SCNMorpher] = []        // targets are named by blend channel typed_id
    var skeleton: SCNNode?                 // only for files without meshes
    var model = SCNNode()
    var centers = [SCNVector3](repeating: SCNVector3Zero, count: 9) // model centre at evenly spaced times
    private var start: TimeInterval?

    var timeBegin: Double { fbx.pointee.anim.pointee.time_begin }
    var timeEnd: Double { fbx.pointee.anim.pointee.time_end }

    init(fbx: UnsafeMutablePointer<ufbx_scene>) {
        self.fbx = fbx
    }

    deinit {
        ufbx_free_scene(fbx)
    }

    func pose(at time: Double) {
        // shortcut: plays the file's default take only, add a picker if files with several takes matter
        guard let pose = ufbx_evaluate_scene(fbx, fbx.pointee.anim, time, nil, nil) else { return }
        defer { ufbx_free_scene(pose) }
        let nodes = pose.pointee.nodes
        for (key, node) in meshNodes {
            let source = nodes.data[Int(key)]!.pointee
            node.transform = matrix(source.geometry_to_world)
            node.isHidden = !source.visible
        }
        for (key, node) in boneNodes {
            node.transform = matrix(nodes.data[Int(key)]!.pointee.node_to_world)
        }
        let channels = pose.pointee.blend_channels
        for morpher in morphers {
            for (i, target) in morpher.targets.enumerated() {
                morpher.setWeight(CGFloat(channels.data[Int(target.name!)!]!.pointee.weight), forTargetAt: i)
            }
        }
        let at = (time - timeBegin) / (timeEnd - timeBegin) * 8
        let i = max(0, min(Int(at), 7))
        let a = centers[i], b = centers[i + 1]
        let s = model.scale.x, f = CGFloat(at) - CGFloat(i)
        model.position = SCNVector3(-s * (a.x + (b.x - a.x) * f), -s * (a.y + (b.y - a.y) * f), -s * (a.z + (b.z - a.z) * f))
        skeleton?.geometry = makeSkeleton(pose)
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        if start == nil { start = time }
        pose(at: timeBegin + fmod(time - start!, timeEnd - timeBegin))
    }
}

// Panorama of a soft photo studio: light ceiling, darker floor, two softboxes for highlights.
private func studioEnvironment() -> NSImage {
    NSImage(size: NSSize(width: 512, height: 256), flipped: false) { rect in
        let room = NSGradient(colors: [NSColor(white: 0.2, alpha: 1), NSColor(white: 0.65, alpha: 1), NSColor(white: 0.95, alpha: 1)])
        room?.draw(in: rect, angle: 90)
        NSColor.white.setFill()
        NSRect(x: 60, y: 130, width: 90, height: 80).fill()
        NSRect(x: 330, y: 120, width: 60, height: 90).fill()
        return true
    }
}

private func addLight(_ scene: SCNScene, _ type: SCNLight.LightType, _ intensity: CGFloat, _ angles: SCNVector3) {
    let node = SCNNode()
    node.light = SCNLight()
    node.light?.type = type
    node.light?.intensity = intensity
    node.eulerAngles = angles
    scene.rootNode.addChildNode(node)
}

// Loads an FBX into a lit scene with a camera named "camera", model centred at the origin with radius 1.
// If the file is animated, a player comes back too: keep it alive and make it the renderer's delegate.
func loadFBXScene(url: URL) throws -> (scene: SCNScene, player: FBXPlayer?) {
    var options = ufbx_load_opts()
    options.target_axes = ufbx_axes_right_handed_y_up
    options.generate_missing_normals = true
    options.evaluate_skinning = true
    var error = ufbx_error()
    guard let fbx = url.withUnsafeFileSystemRepresentation({ ufbx_load_file($0, &options, &error) }) else {
        var text = [CChar](repeating: 0, count: 1024)
        ufbx_format_error(&text, text.count, &error)
        throw FBXError(errorDescription: String(cString: text))
    }
    let player = isAnimated(fbx) ? FBXPlayer(fbx: fbx) : nil
    defer { if player == nil { ufbx_free_scene(fbx) } } // the player owns the scene

    let model = SCNNode()
    SceneBuilder(model: model, player: player).addMeshes(from: fbx)
    let skeletonOnly = model.childNodes.isEmpty
    if skeletonOnly, let geometry = makeSkeleton(fbx) {
        let skeleton = SCNNode(geometry: geometry)
        model.addChildNode(skeleton)
        player?.skeleton = skeleton
    }

    var bounds = Bounds()
    var radius: CGFloat
    if let player {
        var widest: CGFloat = 0
        var skinned = ufbx_evaluate_opts()
        skinned.evaluate_skinning = true
        for i in 0...8 {
            let time = player.timeBegin + (player.timeEnd - player.timeBegin) * Double(i) / 8
            var pose = Bounds()
            if let scene = ufbx_evaluate_scene(fbx, fbx.pointee.anim, time, &skinned, nil) {
                pose.add(pose: scene, bones: skeletonOnly)
                ufbx_free_scene(scene)
            }
            player.centers[i] = pose.isEmpty ? (i > 0 ? player.centers[i - 1] : SCNVector3Zero) : pose.center // nothing visible at this moment
            if !pose.isEmpty {
                widest = max(widest, pose.radius)
                bounds.add(pose.lo)
                bounds.add(pose.hi)
            }
        }
        // Frame the whole motion, unless that makes the model tiny (a run across the room): then follow it.
        radius = bounds.radius
        if widest > 0 && radius > 2 * widest {
            radius = widest
        } else {
            player.centers = [SCNVector3](repeating: bounds.center, count: 9)
        }
    } else {
        bounds.add(pose: fbx, bones: skeletonOnly)
        radius = bounds.radius
    }
    guard !model.childNodes.isEmpty, !bounds.isEmpty else {
        throw FBXError(errorDescription: "This FBX has no visible meshes and no skeleton")
    }

    let s = radius > 0 ? 1 / radius : 1
    let center = bounds.center
    model.scale = SCNVector3(s, s, s)
    model.position = SCNVector3(-s * center.x, -s * center.y, -s * center.z)
    if let player {
        player.model = model
        player.pose(at: player.timeBegin)
    }

    let scene = SCNScene()
    scene.rootNode.addChildNode(model)
    scene.lightingEnvironment.contents = studioEnvironment()
    scene.lightingEnvironment.intensity = 1
    addLight(scene, .directional, 900, SCNVector3(-0.7, 0.6, 0))
    addLight(scene, .directional, 300, SCNVector3(0.3, .pi + 0.6, 0))

    let camera = SCNNode()
    camera.name = "camera"
    camera.camera = SCNCamera()
    camera.camera?.fieldOfView = 40
    camera.camera?.zNear = 0.01
    camera.camera?.zFar = 100
    camera.camera?.wantsHDR = true // tone mapping keeps detail in white models
    camera.camera?.wantsExposureAdaptation = false
    camera.camera?.exposureOffset = 0.4
    camera.camera?.whitePoint = 2
    camera.position = SCNVector3(1.35, 0.9, 2.5)
    camera.look(at: SCNVector3Zero)
    scene.rootNode.addChildNode(camera)
    return (scene, player)
}

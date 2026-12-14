#import "FBXScene.h"
#import "vendor/ufbx/ufbx.h"

// Re-poses the model from the FBX animation on every frame, looping.
@interface FBXPlayer : NSObject <SCNSceneRendererDelegate> {
@public
    ufbx_scene *_fbx;
    NSTimeInterval _start;
    NSMutableDictionary<NSNumber *, SCNNode *> *_meshNodes, *_boneNodes; // keyed by ufbx node typed_id
    NSMutableArray<SCNMorpher *> *_morphers;                             // targets are named by blend channel typed_id
    SCNNode *_skeleton;                                                  // only for files without meshes
    SCNNode *_model;
    SCNVector3 _centers[9]; // model centre at evenly spaced times, followed when the motion travels far
}
@end

static NSError *FBXError(NSString *message) {
    return [NSError errorWithDomain:@"FBXQuickLook" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

// shortcut: embedded textures only, the Quick Look sandbox cannot read files next to the .fbx;
// add a read-only file-access entitlement if external textures matter
static NSImage *LoadTexture(const ufbx_texture *tex) {
    if (tex->file_textures.count) tex = tex->file_textures.data[0];
    if (!tex->content.size) return nil;
    return [[NSImage alloc] initWithData:[NSData dataWithBytes:tex->content.data length:tex->content.size]];
}

static BOOL SetTexture(SCNMaterialProperty *property, const ufbx_material_map *map, NSMutableDictionary *cache) {
    if (!map->texture || !map->texture_enabled) return NO;
    NSNumber *key = @(map->texture->typed_id);
    id image = cache[key] ?: (cache[key] = LoadTexture(map->texture) ?: NSNull.null);
    if (image == NSNull.null) return NO;
    property.contents = image;
    property.wrapS = map->texture->wrap_u == UFBX_WRAP_REPEAT ? SCNWrapModeRepeat : SCNWrapModeClamp;
    property.wrapT = map->texture->wrap_v == UFBX_WRAP_REPEAT ? SCNWrapModeRepeat : SCNWrapModeClamp;
    property.mipFilter = SCNFilterModeLinear;
    return YES;
}

static SCNMaterial *MakeMaterial(const ufbx_material *mat, BOOL blender, NSMutableDictionary *cache) {
    SCNMaterial *out = [SCNMaterial material];
    out.lightingModelName = SCNLightingModelPhysicallyBased;
    out.roughness.contents = @0.5;
    out.metalness.contents = @0;
    out.doubleSided = YES;
    out.diffuse.contents = [NSColor colorWithWhite:0.7 alpha:1];
    if (!mat) return out;
    const ufbx_material_map *base = &mat->pbr.base_color;
    if (!SetTexture(out.diffuse, base, cache) && base->has_value && !base->texture) {
        double f = mat->pbr.base_factor.has_value ? mat->pbr.base_factor.value_real : 1;
        // FBX colours are linear.
        CGFloat rgba[] = {base->value_vec3.x * f, base->value_vec3.y * f, base->value_vec3.z * f, 1};
        CGColorSpaceRef linear = CGColorSpaceCreateWithName(kCGColorSpaceLinearSRGB);
        CGColorRef color = CGColorCreate(linear, rgba);
        out.diffuse.contents = [NSColor colorWithCGColor:color];
        CGColorRelease(color);
        CGColorSpaceRelease(linear);
    }
    const ufbx_material_map *roughness = &mat->pbr.roughness;
    if (!SetTexture(out.roughness, roughness, cache) && roughness->has_value && !roughness->texture)
        out.roughness.contents = @(MAX(roughness->value_real, 0.2)); // a perfect mirror would only show the fake studio
    // Blender stores metalness as ReflectionFactor; other exporters write 1 there for plain materials.
    const ufbx_material_map *metalness = blender ? &mat->fbx.reflection_factor : &mat->pbr.metalness;
    if (!SetTexture(out.metalness, metalness, cache) && metalness->has_value && !metalness->texture)
        out.metalness.contents = @(metalness->value_real);
    SetTexture(out.normal, &mat->pbr.normal_map, cache);
    // Some exporters write opacity 0 for solid materials; an invisible preview helps nobody.
    double opacity = mat->pbr.opacity.has_value ? mat->pbr.opacity.value_real : 1;
    if (opacity > 0.01 && opacity < 1) out.transparency = opacity;
    return out;
}

static SCNMatrix4 ToSCN(const ufbx_matrix *m) {
    const ufbx_vec3 *c = m->cols;
    return (SCNMatrix4){c[0].x, c[0].y, c[0].z, 0, c[1].x, c[1].y, c[1].z, 0,
                        c[2].x, c[2].y, c[2].z, 0, c[3].x, c[3].y, c[3].z, 1};
}

static SCNNode *BoneNode(FBXPlayer *player, const ufbx_node *node, SCNNode *model) {
    NSNumber *key = @(node->typed_id);
    SCNNode *bone = player->_boneNodes[key];
    if (!bone) {
        bone = player->_boneNodes[key] = [SCNNode node];
        [model addChildNode:bone];
    }
    return bone;
}

// `vertices` maps each geometry vertex to its FBX vertex.
static SCNSkinner *MakeSkinner(const ufbx_skin_deformer *skin, SCNGeometry *geometry, const uint32_t *vertices, size_t count,
                               FBXPlayer *player, SCNNode *meshNode, SCNNode *model) {
    // Bone 0 is the mesh node itself, it carries vertices that have no weights.
    NSMutableArray *bones = [NSMutableArray arrayWithObject:meshNode];
    NSMutableArray *inverseBinds = [NSMutableArray arrayWithObject:[NSValue valueWithSCNMatrix4:SCNMatrix4Identity]];
    for (size_t i = 0; i < skin->clusters.count; i++) {
        const ufbx_skin_cluster *cluster = skin->clusters.data[i];
        [bones addObject:cluster->bone_node ? BoneNode(player, cluster->bone_node, model) : meshNode];
        [inverseBinds addObject:[NSValue valueWithSCNMatrix4:cluster->bone_node ? ToSCN(&cluster->geometry_to_bone) : SCNMatrix4Identity]];
    }
    // shortcut: the 4 strongest bones per vertex, SceneKit's GPU skinning takes no more
    NSMutableData *weights = [NSMutableData dataWithLength:count * 4 * sizeof(float)];
    NSMutableData *indices = [NSMutableData dataWithLength:count * 4 * sizeof(uint16_t)];
    float *w = weights.mutableBytes;
    uint16_t *ix = indices.mutableBytes;
    for (size_t i = 0; i < count; i++, w += 4, ix += 4) {
        ufbx_skin_vertex v = vertices[i] < skin->vertices.count ? skin->vertices.data[vertices[i]] : (ufbx_skin_vertex){0};
        float total = 0;
        for (uint32_t k = 0; k < MIN(v.num_weights, 4); k++) {
            ufbx_skin_weight sw = skin->weights.data[v.weight_begin + k];
            ix[k] = sw.cluster_index + 1;
            total += w[k] = sw.weight;
        }
        if (total > 0) for (int k = 0; k < 4; k++) w[k] /= total;
        else w[0] = 1, ix[0] = 0;
    }
    return [SCNSkinner skinnerWithBaseGeometry:geometry
                                         bones:bones
                     boneInverseBindTransforms:inverseBinds
                                   boneWeights:[SCNGeometrySource geometrySourceWithData:weights semantic:SCNGeometrySourceSemanticBoneWeights vectorCount:count
                                                                         floatComponents:YES componentsPerVector:4 bytesPerComponent:sizeof(float)
                                                                              dataOffset:0 dataStride:4 * sizeof(float)]
                                   boneIndices:[SCNGeometrySource geometrySourceWithData:indices semantic:SCNGeometrySourceSemanticBoneIndices vectorCount:count
                                                                         floatComponents:NO componentsPerVector:4 bytesPerComponent:sizeof(uint16_t)
                                                                              dataOffset:0 dataStride:4 * sizeof(uint16_t)]];
}

static SCNMorpher *MakeMorpher(const ufbx_mesh *mesh, const uint32_t *vertices, size_t count) {
    NSMutableArray *targets = [NSMutableArray array];
    // Zero normal offsets keep the mesh's smooth normals; without them SceneKit shades every triangle flat.
    NSData *noChange = [NSMutableData dataWithLength:count * sizeof(SCNVector3)];
    for (size_t i = 0; i < mesh->blend_deformers.count; i++) {
        const ufbx_blend_deformer *blend = mesh->blend_deformers.data[i];
        for (size_t j = 0; j < blend->channels.count; j++) {
            const ufbx_blend_channel *channel = blend->channels.data[j];
            if (!channel->target_shape) continue; // shortcut: in-between shapes are skipped, only the final one is blended
            NSMutableData *offsets = [NSMutableData dataWithLength:count * sizeof(SCNVector3)];
            for (size_t k = 0; k < count; k++) {
                ufbx_vec3 d = ufbx_get_blend_shape_vertex_offset(channel->target_shape, vertices[k]);
                ((SCNVector3 *)offsets.mutableBytes)[k] = SCNVector3Make(d.x, d.y, d.z);
            }
            SCNGeometry *target = [SCNGeometry geometryWithSources:@[[SCNGeometrySource geometrySourceWithVertices:offsets.bytes count:count],
                                                                      [SCNGeometrySource geometrySourceWithNormals:noChange.bytes count:count]]
                                                           elements:nil];
            target.name = @(channel->typed_id).stringValue;
            [targets addObject:target];
        }
    }
    if (!targets.count) return nil;
    SCNMorpher *morpher = [SCNMorpher new];
    morpher.calculationMode = SCNMorpherCalculationModeAdditive;
    morpher.targets = targets;
    return morpher;
}

// Without a player the current pose is baked into world-space vertices; with one, vertices stay local and nodes move them.
static SCNNode *MakePart(const ufbx_node *node, const ufbx_mesh *mesh, const ufbx_mesh_part *part,
                         FBXPlayer *player, SCNNode *meshNode, SCNNode *model) {
    size_t count = part->num_triangles * 3, n = 0;
    NSMutableData *positions = [NSMutableData dataWithLength:count * sizeof(SCNVector3)];
    NSMutableData *normals = [NSMutableData dataWithLength:count * sizeof(SCNVector3)];
    NSMutableData *uvs = [NSMutableData dataWithLength:count * sizeof(CGPoint)];
    NSMutableData *vertices = [NSMutableData dataWithLength:count * sizeof(uint32_t)];
    NSMutableData *corners = [NSMutableData dataWithLength:MAX(mesh->max_face_triangles, 1) * 3 * sizeof(uint32_t)];
    SCNVector3 *p = positions.mutableBytes, *nrm = normals.mutableBytes;
    CGPoint *uv = uvs.mutableBytes;
    uint32_t *tri = corners.mutableBytes, *vertex = vertices.mutableBytes;

    const ufbx_skin_deformer *skin = player && mesh->skin_deformers.count ? mesh->skin_deformers.data[0] : NULL;
    const ufbx_vertex_vec3 *srcPosition = player ? &mesh->vertex_position : &mesh->skinned_position;
    const ufbx_vertex_vec3 *srcNormal = player ? &mesh->vertex_normal : &mesh->skinned_normal;
    ufbx_matrix toWorld = !player && mesh->skinned_is_local ? node->geometry_to_world : ufbx_identity_matrix;
    ufbx_matrix normalToWorld = ufbx_matrix_for_normals(&toWorld);
    BOOL mirrored = ufbx_matrix_determinant(&toWorld) < 0;

    for (size_t f = 0; f < part->face_indices.count; f++) {
        ufbx_face face = mesh->faces.data[part->face_indices.data[f]];
        uint32_t tris = ufbx_triangulate_face(tri, corners.length / sizeof(uint32_t), mesh, face);
        for (uint32_t i = 0; i < tris * 3 && n < count; i++, n++) {
            uint32_t ix = tri[mirrored ? i - i % 3 + (2 - i % 3) : i];
            ufbx_vec3 v = ufbx_transform_position(&toWorld, ufbx_get_vertex_vec3(srcPosition, ix));
            ufbx_vec3 d = ufbx_vec3_normalize(ufbx_transform_direction(&normalToWorld, ufbx_get_vertex_vec3(srcNormal, ix)));
            p[n] = SCNVector3Make(v.x, v.y, v.z);
            nrm[n] = SCNVector3Make(d.x, d.y, d.z);
            vertex[n] = mesh->vertex_indices.data[ix];
            if (mesh->vertex_uv.exists) {
                ufbx_vec2 t = ufbx_get_vertex_vec2(&mesh->vertex_uv, ix);
                uv[n] = CGPointMake(t.x, 1 - t.y);
            }
        }
    }
    if (!n) return nil;
    NSMutableData *indices = [NSMutableData dataWithLength:n * sizeof(uint32_t)];
    for (uint32_t i = 0; i < n; i++) ((uint32_t *)indices.mutableBytes)[i] = i;
    SCNGeometry *geometry = [SCNGeometry
        geometryWithSources:@[[SCNGeometrySource geometrySourceWithVertices:p count:n],
                              [SCNGeometrySource geometrySourceWithNormals:nrm count:n],
                              [SCNGeometrySource geometrySourceWithTextureCoordinates:uv count:n]]
                   elements:@[[SCNGeometryElement geometryElementWithData:indices
                                                            primitiveType:SCNGeometryPrimitiveTypeTriangles
                                                           primitiveCount:n / 3
                                                            bytesPerIndex:sizeof(uint32_t)]]];
    SCNNode *out = [SCNNode nodeWithGeometry:geometry];
    out.morpher = player ? MakeMorpher(mesh, vertex, n) : nil;
    if (out.morpher) [player->_morphers addObject:out.morpher];
    if (skin) out.skinner = MakeSkinner(skin, geometry, vertex, n, player, meshNode, model);
    return out;
}

// Animation-only files (Mixamo "without skin") have no meshes, so draw their bones as lines.
static SCNGeometry *MakeSkeleton(const ufbx_scene *fbx) {
    NSMutableData *points = [NSMutableData data], *indices = [NSMutableData data];
    uint32_t n = 0;
    for (size_t i = 0; i < fbx->nodes.count; i++) {
        const ufbx_node *node = fbx->nodes.data[i];
        if (!node->bone || !node->parent || !node->parent->bone) continue;
        ufbx_vec3 a = node->parent->node_to_world.cols[3], b = node->node_to_world.cols[3];
        SCNVector3 line[] = {SCNVector3Make(a.x, a.y, a.z), SCNVector3Make(b.x, b.y, b.z)};
        uint32_t ix[] = {n, n + 1};
        [points appendBytes:line length:sizeof line];
        [indices appendBytes:ix length:sizeof ix];
        n += 2;
    }
    if (!n) return nil;
    SCNGeometry *geometry = [SCNGeometry
        geometryWithSources:@[[SCNGeometrySource geometrySourceWithVertices:points.bytes count:n]]
                   elements:@[[SCNGeometryElement geometryElementWithData:indices
                                                            primitiveType:SCNGeometryPrimitiveTypeLine
                                                           primitiveCount:n / 2
                                                            bytesPerIndex:sizeof(uint32_t)]]];
    geometry.firstMaterial.lightingModelName = SCNLightingModelConstant;
    geometry.firstMaterial.diffuse.contents = NSColor.whiteColor;
    return geometry;
}

// Panorama of a soft photo studio: light ceiling, darker floor, two softboxes for highlights.
static NSImage *StudioEnvironment(void) {
    return [NSImage imageWithSize:NSMakeSize(512, 256) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        NSGradient *room = [[NSGradient alloc] initWithColors:@[[NSColor colorWithWhite:0.2 alpha:1], [NSColor colorWithWhite:0.65 alpha:1],
                                                                [NSColor colorWithWhite:0.95 alpha:1]]];
        [room drawInRect:rect angle:90];
        [NSColor.whiteColor setFill];
        NSRectFill(NSMakeRect(60, 130, 90, 80));
        NSRectFill(NSMakeRect(330, 120, 60, 90));
        return YES;
    }];
}

static void AddLight(SCNScene *scene, SCNLightType type, CGFloat intensity, SCNVector3 angles) {
    SCNNode *node = [SCNNode node];
    node.light = [SCNLight light];
    node.light.type = type;
    node.light.intensity = intensity;
    node.eulerAngles = angles;
    [scene.rootNode addChildNode:node];
}

static void AddMeshes(SCNNode *model, const ufbx_scene *fbx, FBXPlayer *player) {
    BOOL blender = fbx->metadata.exporter == UFBX_EXPORTER_BLENDER_BINARY || fbx->metadata.exporter == UFBX_EXPORTER_BLENDER_ASCII;
    NSMutableDictionary *textures = [NSMutableDictionary dictionary], *materials = [NSMutableDictionary dictionary];
    for (size_t i = 0; i < fbx->nodes.count; i++) {
        const ufbx_node *node = fbx->nodes.data[i];
        const ufbx_mesh *mesh = node->mesh;
        if (!mesh || (!node->visible && !player)) continue; // visibility can be animated
        SCNNode *meshNode = [SCNNode node];
        for (size_t j = 0; j < mesh->material_parts.count; j++) {
            SCNNode *part = MakePart(node, mesh, &mesh->material_parts.data[j], player, meshNode, model);
            if (!part) continue;
            const ufbx_material *mat = j < node->materials.count ? node->materials.data[j] : NULL;
            NSNumber *key = mat ? @(mat->typed_id) : @(-1);
            part.geometry.materials = @[materials[key] ?: (materials[key] = MakeMaterial(mat, blender, textures))];
            [meshNode addChildNode:part];
        }
        if (!meshNode.childNodes.count) continue;
        [model addChildNode:meshNode];
        if (player) player->_meshNodes[@(node->typed_id)] = meshNode;
    }
}

static void Extend(ufbx_vec3 v, SCNVector3 *lo, SCNVector3 *hi) {
    *lo = SCNVector3Make(MIN(lo->x, v.x), MIN(lo->y, v.y), MIN(lo->z, v.z));
    *hi = SCNVector3Make(MAX(hi->x, v.x), MAX(hi->y, v.y), MAX(hi->z, v.z));
}

static SCNVector3 Center(SCNVector3 lo, SCNVector3 hi) {
    return SCNVector3Make((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, (lo.z + hi.z) / 2);
}

static double Radius(SCNVector3 lo, SCNVector3 hi) {
    return sqrt(pow(hi.x - lo.x, 2) + pow(hi.y - lo.y, 2) + pow(hi.z - lo.z, 2)) / 2;
}

// Grows the bounds by everything visible in this pose: meshes, or bones when there are none.
static void AddBounds(const ufbx_scene *fbx, BOOL bones, SCNVector3 *lo, SCNVector3 *hi) {
    for (size_t i = 0; i < fbx->nodes.count; i++) {
        const ufbx_node *node = fbx->nodes.data[i];
        const ufbx_mesh *mesh = node->mesh;
        if (bones && node->bone) Extend(node->node_to_world.cols[3], lo, hi);
        if (bones || !mesh || !node->visible) continue;
        for (size_t j = 0; j < mesh->vertex_indices.count; j++) {
            ufbx_vec3 v = ufbx_get_vertex_vec3(&mesh->skinned_position, j);
            Extend(mesh->skinned_is_local ? ufbx_transform_position(&node->geometry_to_world, v) : v, lo, hi);
        }
    }
}

static BOOL IsAnimated(const ufbx_scene *fbx) {
    if (fbx->anim->time_end <= fbx->anim->time_begin) return NO;
    for (size_t i = 0; i < fbx->anim_curves.count; i++)
        if (fbx->anim_curves.data[i]->max_value - fbx->anim_curves.data[i]->min_value > 1e-4) return YES;
    return NO;
}

@implementation FBXPlayer

- (void)dealloc {
    ufbx_free_scene(_fbx);
}

- (void)poseAtTime:(double)time {
    // shortcut: plays the file's default take only, add a picker if files with several takes matter
    ufbx_scene *pose = ufbx_evaluate_scene(_fbx, _fbx->anim, time, NULL, NULL);
    if (!pose) return;
    [_meshNodes enumerateKeysAndObjectsUsingBlock:^(NSNumber *key, SCNNode *node, BOOL *stop) {
        const ufbx_node *source = pose->nodes.data[key.unsignedIntValue];
        node.transform = ToSCN(&source->geometry_to_world);
        node.hidden = !source->visible;
    }];
    [_boneNodes enumerateKeysAndObjectsUsingBlock:^(NSNumber *key, SCNNode *node, BOOL *stop) {
        node.transform = ToSCN(&pose->nodes.data[key.unsignedIntValue]->node_to_world);
    }];
    for (SCNMorpher *morpher in _morphers)
        for (NSUInteger i = 0; i < morpher.targets.count; i++)
            [morpher setWeight:pose->blend_channels.data[morpher.targets[i].name.intValue]->weight forTargetAtIndex:i];
    double at = (time - _fbx->anim->time_begin) / (_fbx->anim->time_end - _fbx->anim->time_begin) * 8;
    int i = MAX(0, MIN((int)at, 7));
    SCNVector3 a = _centers[i], b = _centers[i + 1];
    double s = _model.scale.x, f = at - i;
    _model.position = SCNVector3Make(-s * (a.x + (b.x - a.x) * f), -s * (a.y + (b.y - a.y) * f), -s * (a.z + (b.z - a.z) * f));
    if (_skeleton) _skeleton.geometry = MakeSkeleton(pose);
    ufbx_free_scene(pose);
}

- (void)renderer:(id<SCNSceneRenderer>)renderer updateAtTime:(NSTimeInterval)time {
    if (!_start) _start = time;
    double begin = _fbx->anim->time_begin;
    [self poseAtTime:begin + fmod(time - _start, _fbx->anim->time_end - begin)];
}

@end

SCNScene *FBXLoadScene(NSURL *url, id<SCNSceneRendererDelegate> *playerOut, NSError **error) {
    *playerOut = nil;
    ufbx_load_opts opts = {0};
    opts.target_axes = ufbx_axes_right_handed_y_up;
    opts.generate_missing_normals = true;
    opts.evaluate_skinning = true;
    ufbx_error err;
    ufbx_scene *fbx = ufbx_load_file(url.fileSystemRepresentation, &opts, &err);
    if (!fbx) {
        char text[1024];
        ufbx_format_error(text, sizeof text, &err);
        if (error) *error = FBXError(@(text) ?: @"Cannot read FBX");
        return nil;
    }

    FBXPlayer *player = nil;
    if (IsAnimated(fbx)) {
        player = [FBXPlayer new];
        player->_fbx = fbx;
        player->_meshNodes = [NSMutableDictionary dictionary];
        player->_boneNodes = [NSMutableDictionary dictionary];
        player->_morphers = [NSMutableArray array];
    }
    SCNNode *model = [SCNNode node];
    AddMeshes(model, fbx, player);
    BOOL skeletonOnly = !model.childNodes.count;
    if (skeletonOnly) {
        SCNGeometry *geometry = MakeSkeleton(fbx);
        if (geometry) {
            SCNNode *skeleton = [SCNNode nodeWithGeometry:geometry];
            [model addChildNode:skeleton];
            if (player) player->_skeleton = skeleton;
        }
    }

    SCNVector3 lo = SCNVector3Make(INFINITY, INFINITY, INFINITY), hi = SCNVector3Make(-INFINITY, -INFINITY, -INFINITY);
    double radius;
    if (player) {
        double widest = 0;
        ufbx_evaluate_opts skinned = {.evaluate_skinning = true};
        const ufbx_anim *anim = fbx->anim;
        for (int i = 0; i <= 8; i++) {
            ufbx_scene *pose = ufbx_evaluate_scene(fbx, anim, anim->time_begin + (anim->time_end - anim->time_begin) * i / 8, &skinned, NULL);
            SCNVector3 a = SCNVector3Make(INFINITY, INFINITY, INFINITY), b = SCNVector3Make(-INFINITY, -INFINITY, -INFINITY);
            if (pose) AddBounds(pose, skeletonOnly, &a, &b);
            ufbx_free_scene(pose);
            if (a.x > b.x) a = b = i ? player->_centers[i - 1] : SCNVector3Zero; // nothing visible at this moment
            player->_centers[i] = Center(a, b);
            widest = MAX(widest, Radius(a, b));
            Extend((ufbx_vec3){.x = a.x, .y = a.y, .z = a.z}, &lo, &hi);
            Extend((ufbx_vec3){.x = b.x, .y = b.y, .z = b.z}, &lo, &hi);
        }
        // Frame the whole motion, unless that makes the model tiny (a run across the room): then follow it.
        radius = Radius(lo, hi);
        if (widest > 0 && radius > 2 * widest) radius = widest;
        else for (int i = 0; i <= 8; i++) player->_centers[i] = Center(lo, hi);
    } else {
        AddBounds(fbx, skeletonOnly, &lo, &hi);
        radius = Radius(lo, hi);
        ufbx_free_scene(fbx);
    }
    if (!model.childNodes.count || lo.x > hi.x) {
        if (error) *error = FBXError(@"This FBX has no visible meshes and no skeleton");
        return nil;
    }
    *playerOut = player;

    double s = radius > 0 ? 1 / radius : 1;
    SCNVector3 center = Center(lo, hi);
    model.scale = SCNVector3Make(s, s, s);
    model.position = SCNVector3Make(-s * center.x, -s * center.y, -s * center.z);
    if (player) {
        player->_model = model;
        [player poseAtTime:player->_fbx->anim->time_begin];
    }

    SCNScene *scene = [SCNScene scene];
    [scene.rootNode addChildNode:model];
    scene.lightingEnvironment.contents = StudioEnvironment();
    scene.lightingEnvironment.intensity = 1;
    AddLight(scene, SCNLightTypeDirectional, 900, SCNVector3Make(-0.7, 0.6, 0));
    AddLight(scene, SCNLightTypeDirectional, 300, SCNVector3Make(0.3, M_PI + 0.6, 0));

    SCNNode *camera = [SCNNode node];
    camera.name = @"camera";
    camera.camera = [SCNCamera camera];
    camera.camera.fieldOfView = 40;
    camera.camera.zNear = 0.01;
    camera.camera.zFar = 100;
    camera.camera.wantsHDR = YES; // tone mapping keeps detail in white models
    camera.camera.wantsExposureAdaptation = NO;
    camera.camera.exposureOffset = 0.4;
    camera.camera.whitePoint = 2;
    camera.position = SCNVector3Make(1.35, 0.9, 2.5);
    [camera lookAt:SCNVector3Zero];
    [scene.rootNode addChildNode:camera];
    return scene;
}

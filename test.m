#import "FBXScene.m" // gives the test access to the baked-pose path

static NSBitmapImageRep *Render(SCNScene *scene) {
    SCNRenderer *renderer = [SCNRenderer rendererWithDevice:nil options:nil];
    renderer.scene = scene;
    renderer.pointOfView = [scene.rootNode childNodeWithName:@"camera" recursively:NO];
    NSImage *image = [renderer snapshotAtTime:0 withSize:CGSizeMake(480, 360) antialiasingMode:SCNAntialiasingModeMultisampling4X];
    return [NSBitmapImageRep imageRepWithData:image.TIFFRepresentation];
}

static void Save(NSBitmapImageRep *rep, const char *dir, int i, const char *suffix) {
    NSString *out = [NSString stringWithFormat:@"%s/%02d%s.png", dir, i, suffix];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:out atomically:YES];
}

// Usage: test <out-dir> <file.fbx>... Renders each file to PNG; fails if one does not load or renders blank,
// or if an animated file's GPU-posed frame differs from the same frame posed by ufbx on the CPU.
int main(int argc, const char **argv) {
    int failures = 0;
    for (int i = 2; i < argc; i++) @autoreleasepool {
        NSDate *start = [NSDate date];
        NSError *error = nil;
        id<SCNSceneRendererDelegate> delegate = nil;
        SCNScene *scene = FBXLoadScene([NSURL fileURLWithPath:@(argv[i])], &delegate, &error);
        if (!scene) {
            printf("FAIL %s: %s\n", argv[i], error.localizedDescription.UTF8String);
            failures++;
            continue;
        }
        double seconds = -start.timeIntervalSinceNow, frameMs = 0;
        FBXPlayer *player = (FBXPlayer *)delegate;
        const ufbx_anim *anim = player ? player->_fbx->anim : NULL;
        double time = player ? anim->time_begin + (anim->time_end - anim->time_begin) * 0.4 : 0;
        if (player) {
            NSDate *t = [NSDate date];
            [player poseAtTime:time];
            frameMs = -t.timeIntervalSinceNow * 1000;
        }
        NSBitmapImageRep *rep = Render(scene);
        Save(rep, argv[1], i - 1, "");

        NSBitmapImageRep *expected = rep;
        if (player && !player->_skeleton) {
            ufbx_evaluate_opts skinned = {.evaluate_skinning = true};
            ufbx_scene *pose = ufbx_evaluate_scene(player->_fbx, anim, time, &skinned, NULL);
            SCNNode *model = scene.rootNode.childNodes[0], *baked = [SCNNode node];
            AddMeshes(baked, pose, nil);
            baked.transform = model.transform;
            [scene.rootNode replaceChildNode:model with:baked];
            expected = Render(scene);
            Save(expected, argv[1], i - 1, "-expected");
            ufbx_free_scene(pose);
        }
        int covered = 0, differ = 0;
        for (int y = 0; y < rep.pixelsHigh; y += 4)
            for (int x = 0; x < rep.pixelsWide; x += 4) {
                NSColor *a = [rep colorAtX:x y:y], *b = [expected colorAtX:x y:y];
                covered += a.alphaComponent > 0.5 || b.alphaComponent > 0.5;
                differ += fabs(a.alphaComponent - b.alphaComponent) + fabs(a.redComponent - b.redComponent) +
                          fabs(a.greenComponent - b.greenComponent) + fabs(a.blueComponent - b.blueComponent) > 0.3;
            }
        // 5%: ufbx recomputes normals when skinning while the player keeps the file's own, so shading differs slightly.
        BOOL ok = covered && differ <= covered * 0.05;
        printf("%s %02d load=%.2fs%s covered=%d differ=%d %s\n", ok ? "ok  " : "FAIL", i - 1, seconds,
               player ? [NSString stringWithFormat:@" animated pose=%.1fms", frameMs].UTF8String : "", covered, differ, argv[i]);
        failures += !ok;
    }
    return failures != 0;
}

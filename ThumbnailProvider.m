#import <QuickLookThumbnailing/QuickLookThumbnailing.h>
#import "FBXScene.h"

@interface ThumbnailProvider : QLThumbnailProvider
@end

@implementation ThumbnailProvider

- (void)provideThumbnailForFileRequest:(QLFileThumbnailRequest *)request
                     completionHandler:(void (^)(QLThumbnailReply *, NSError *))handler {
    NSError *error = nil;
    id<SCNSceneRendererDelegate> player = nil; // unused: the scene is already in its first pose
    SCNScene *scene = FBXLoadScene(request.fileURL, &player, &error);
    if (!scene) {
        handler(nil, error);
        return;
    }
    CGFloat side = MIN(request.maximumSize.width, request.maximumSize.height);
    SCNRenderer *renderer = [SCNRenderer rendererWithDevice:nil options:nil];
    renderer.scene = scene;
    renderer.pointOfView = [scene.rootNode childNodeWithName:@"camera" recursively:NO];
    NSImage *image = [renderer snapshotAtTime:0
                                     withSize:CGSizeMake(side * request.scale, side * request.scale)
                             antialiasingMode:SCNAntialiasingModeMultisampling4X];
    handler([QLThumbnailReply replyWithContextSize:CGSizeMake(side, side) currentContextDrawingBlock:^BOOL {
        NSRect rect = NSMakeRect(0, 0, side, side);
        [[NSColor colorWithWhite:0.22 alpha:1] setFill];
        NSRectFill(rect);
        [image drawInRect:rect];
        return YES;
    }], nil);
}

@end

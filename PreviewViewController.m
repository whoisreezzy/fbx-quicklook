#import <Quartz/Quartz.h>
#import "FBXScene.h"

@interface PreviewViewController : NSViewController <QLPreviewingController>
@end

@implementation PreviewViewController {
    id<SCNSceneRendererDelegate> _player; // SCNView does not retain its delegate
}

- (void)loadView {
    SCNView *view = [[SCNView alloc] initWithFrame:NSMakeRect(0, 0, 900, 650)];
    view.allowsCameraControl = YES;
    view.antialiasingMode = SCNAntialiasingModeMultisampling4X;
    view.backgroundColor = [NSColor colorWithWhite:0.22 alpha:1];
    self.view = view;
    self.preferredContentSize = view.frame.size;
}

- (void)preparePreviewOfFileAtURL:(NSURL *)url completionHandler:(void (^)(NSError *))handler {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        id<SCNSceneRendererDelegate> player = nil;
        SCNScene *scene = FBXLoadScene(url, &player, &error);
        dispatch_async(dispatch_get_main_queue(), ^{
            SCNView *view = (SCNView *)self.view;
            self->_player = player;
            view.delegate = player;
            view.rendersContinuously = player != nil;
            view.scene = scene;
            view.pointOfView = [scene.rootNode childNodeWithName:@"camera" recursively:NO];
            handler(error);
        });
    });
}

@end

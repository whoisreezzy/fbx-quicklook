#import <SceneKit/SceneKit.h>

// Loads an FBX into a lit scene with a camera named "camera", model centred at the origin with radius 1.
// If the file is animated, *player is set: keep it alive and use it as the renderer's delegate.
SCNScene *FBXLoadScene(NSURL *url, id<SCNSceneRendererDelegate> *player, NSError **error);

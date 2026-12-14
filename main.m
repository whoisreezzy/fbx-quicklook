#import <Cocoa/Cocoa.h>

// macOS only loads a Quick Look extension that lives inside an app; this app has no other job.
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp activateIgnoringOtherApps:YES];
        NSAlert *alert = [NSAlert new];
        if ([NSBundle.mainBundle.bundlePath containsString:@"/Applications/"]) {
            alert.messageText = @"FBX Quick Look is installed";
            alert.informativeText = @"Select an .fbx file in Finder and press Space. Drag to rotate, scroll to move, pinch to zoom.";
        } else {
            alert.messageText = @"Move FBX Quick Look to Applications";
            alert.informativeText = @"Drag the app to the Applications folder, then open it from there.";
        }
        [alert runModal];
    }
}

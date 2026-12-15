import Cocoa

// macOS only loads a Quick Look extension that lives inside an app; this app has no other job.
NSApplication.shared.activate(ignoringOtherApps: true)
let alert = NSAlert()
if Bundle.main.bundlePath.contains("/Applications/") {
    alert.messageText = "FBX Quick Look is installed"
    alert.informativeText = "Select an .fbx file in Finder and press Space. Drag to rotate, scroll to move, pinch to zoom."
} else {
    alert.messageText = "Move FBX Quick Look to Applications"
    alert.informativeText = "Drag the app to the Applications folder, then open it from there."
}
alert.window.level = .floating // without a Dock icon the app may not come to the front, so keep the alert above other windows
alert.runModal()

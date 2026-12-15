import QuickLookThumbnailing
import SceneKit

@objc(ThumbnailProvider)
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest,
                                   _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        let scene: SCNScene
        do {
            scene = try loadFBXScene(url: request.fileURL).scene // the scene is already in its first pose
        } catch {
            handler(nil, error)
            return
        }
        let side = min(request.maximumSize.width, request.maximumSize.height)
        let renderer = SCNRenderer(device: nil, options: nil)
        renderer.scene = scene
        renderer.pointOfView = scene.rootNode.childNode(withName: "camera", recursively: false)
        let image = renderer.snapshot(atTime: 0, with: CGSize(width: side * request.scale, height: side * request.scale),
                                      antialiasingMode: .multisampling4X)
        handler(QLThumbnailReply(contextSize: CGSize(width: side, height: side)) {
            let rect = NSRect(x: 0, y: 0, width: side, height: side)
            NSColor(white: 0.22, alpha: 1).setFill()
            rect.fill()
            image.draw(in: rect)
            return true
        }, nil)
    }
}

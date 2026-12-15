import Quartz
import SceneKit

@objc(PreviewViewController)
final class PreviewViewController: NSViewController, QLPreviewingController {
    private var player: FBXPlayer? // SCNView does not retain its delegate

    override func loadView() {
        let view = SCNView(frame: NSRect(x: 0, y: 0, width: 900, height: 650))
        view.allowsCameraControl = true
        view.antialiasingMode = .multisampling4X
        view.backgroundColor = NSColor(white: 0.22, alpha: 1)
        self.view = view
        preferredContentSize = view.frame.size
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try loadFBXScene(url: url) }
            DispatchQueue.main.async {
                let view = self.view as! SCNView
                switch result {
                case .success(let (scene, player)):
                    self.player = player
                    view.delegate = player
                    view.rendersContinuously = player != nil
                    view.scene = scene
                    view.pointOfView = scene.rootNode.childNode(withName: "camera", recursively: false)
                    handler(nil)
                case .failure(let error):
                    handler(error)
                }
            }
        }
    }
}

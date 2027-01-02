import Flutter
import UIKit

/// Makes the window that `Main.storyboard` makes in the stock app: no open tool compiles storyboards.
class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    if let windowScene = scene as? UIWindowScene {
      let controller = FlutterViewController(project: nil, nibName: nil, bundle: nil)
      controller.setFlutterViewDidRenderCallback(writeFirstFrameMarker)
      let window = UIWindow(windowScene: windowScene)
      window.rootViewController = controller
      self.window = window
      window.makeKeyAndVisible()
    }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  /// Tells a test on the Mac that the app drew its first frame.
  private func writeFirstFrameMarker() {
    guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
    try? "first-frame\n".write(to: dir.appendingPathComponent("first-frame.txt"), atomically: true, encoding: .utf8)
  }
}

import Flutter
import UIKit

/// The app's one scene. Flutter's own scene handling stays (every override calls super); links
/// and shares reach Dart through DshPlugin's scene delegate. On top of it, the privacy cover
/// (PrivacyChannel).
class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    PrivacyChannel.shared.sceneConnected(window: window)
  }

  override func sceneWillEnterForeground(_ scene: UIScene) {
    super.sceneWillEnterForeground(scene)
    PrivacyChannel.shared.sceneWillEnterForeground(window: window)
  }

  override func sceneWillResignActive(_ scene: UIScene) {
    super.sceneWillResignActive(scene)
    PrivacyChannel.shared.sceneWillResignActive(in: window)
  }

  override func sceneDidEnterBackground(_ scene: UIScene) {
    super.sceneDidEnterBackground(scene)
    PrivacyChannel.shared.sceneDidEnterBackground()
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    StartupWatch.shared.arm((scene as? UIWindowScene)?.windows.first)
    PrivacyChannel.shared.sceneDidBecomeActive()
  }
}

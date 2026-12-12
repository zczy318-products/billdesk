import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    let fileURLs = connectionOptions.urlContexts.map(\.url).filter(\.isFileURL)
    if !fileURLs.isEmpty {
      IncomingIntakeManager.shared.stageOpenInURLs(fileURLs)
    }
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    let fileURLs = URLContexts.map(\.url).filter(\.isFileURL)
    if !fileURLs.isEmpty {
      IncomingIntakeManager.shared.stageOpenInURLs(fileURLs)
    }
    let nonFileContexts = URLContexts.filter { !$0.url.isFileURL }
    if !nonFileContexts.isEmpty {
      super.scene(scene, openURLContexts: nonFileContexts)
    }
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    IncomingIntakeManager.shared.notifyIncomingFiles()
  }
}

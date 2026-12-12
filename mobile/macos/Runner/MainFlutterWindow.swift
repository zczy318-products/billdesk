import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  @IBAction func openSettings(_ sender: Any?) {
    guard let controller = contentViewController as? FlutterViewController else { return }
    FlutterMethodChannel(name: "billdesk/desktop-menu", binaryMessenger: controller.engine.binaryMessenger)
      .invokeMethod("settings", arguments: nil)
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    self.title = "青账 · 桌面工作台"
    self.minSize = NSSize(width: 960, height: 640)
    self.backgroundColor = NSColor(calibratedRed: 0.902, green: 0.902, blue: 0.894, alpha: 1.0)
    self.setContentSize(NSSize(width: 1320, height: 840))
    self.center()

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}

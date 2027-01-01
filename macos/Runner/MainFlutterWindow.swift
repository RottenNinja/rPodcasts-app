import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // Opens a web or mail address in the app the Mac has for it.
    FlutterMethodChannel(name: "rpodcasts/links", binaryMessenger: flutterViewController.engine.binaryMessenger).setMethodCallHandler { call, result in
      guard call.method == "open", let text = call.arguments as? String else { return result(FlutterMethodNotImplemented) }
      result(URL(string: text).map { NSWorkspace.shared.open($0) } ?? false)
    }

    super.awakeFromNib()
  }
}

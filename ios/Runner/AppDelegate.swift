import Flutter
import Network
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, UIDocumentPickerDelegate {
  private var saving: FlutterResult?
  // Watched from launch, so asking whether the phone has internet answers at once.
  private let path = NWPathMonitor()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    path.start(queue: DispatchQueue(label: "rpodcasts.path"))
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // The name shown on the server's Devices page, so sign-in needn't ask for one.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "DeviceName") {
      FlutterMethodChannel(name: "rpodcasts/device", binaryMessenger: registrar.messenger()).setMethodCallHandler { call, result in
        switch call.method {
        case "name": result(UIDevice.current.name)
        case "online": result(self.path.currentPath.status == .satisfied)
        default: result(FlutterMethodNotImplemented)
        }
      }
    }
    // Opens a web or mail address in the app the phone has for it.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LinkOpener") {
      FlutterMethodChannel(name: "rpodcasts/links", binaryMessenger: registrar.messenger()).setMethodCallHandler { call, result in
        guard call.method == "open", let text = call.arguments as? String else { return result(FlutterMethodNotImplemented) }
        guard let url = URL(string: text) else { return result(false) }
        UIApplication.shared.open(url, options: [:]) { result($0) }
      }
    }
    // Saves text through the system "save to" picker, so the user chooses where the file goes.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "FileSaver") {
      FlutterMethodChannel(name: "rpodcasts/files", binaryMessenger: registrar.messenger()).setMethodCallHandler { [weak self] call, result in
        guard let self, call.method == "save", let args = call.arguments as? [String: String], let name = args["name"], let text = args["text"] else {
          return result(FlutterMethodNotImplemented)
        }
        self.save(name: name, text: text, result: result)
      }
    }
  }

  private func save(name: String, text: String, result: @escaping FlutterResult) {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    do {
      try text.write(to: file, atomically: true, encoding: .utf8)
    } catch {
      return result(FlutterError(code: "save", message: error.localizedDescription, details: nil))
    }
    let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
    guard var top = root else {
      return result(FlutterError(code: "save", message: "No window to show the file picker in", details: nil))
    }
    while let next = top.presentedViewController { top = next }
    saving?(false)
    saving = result
    let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
    picker.delegate = self
    top.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    saving?(true)
    saving = nil
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    saving?(false)
    saving = nil
  }
}

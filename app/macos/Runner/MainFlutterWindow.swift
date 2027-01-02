import Cocoa
import FlutterMacOS
#if canImport(window_manager)
import window_manager
#endif

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    registerDesktopChannel(controller: flutterViewController)

    super.awakeFromNib()
  }

  override public func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    super.order(place, relativeTo: otherWin)
    #if canImport(window_manager)
    hiddenWindowAtLaunch()
    #endif
  }

  private func registerDesktopChannel(controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "com.halolab.z30/desktop",
      binaryMessenger: controller.engine.binaryMessenger
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "trashFiles":
        guard let args = call.arguments as? [String: Any],
              let paths = args["paths"] as? [String] else {
          result(false)
          return
        }
        DispatchQueue.global(qos: .userInitiated).async {
          let fm = FileManager.default
          var allOk = true
          for path in paths {
            let url = URL(fileURLWithPath: path)
            guard fm.fileExists(atPath: path) else { continue }
            do {
              try fm.trashItem(at: url, resultingItemURL: nil)
            } catch {
              allOk = false
            }
          }
          DispatchQueue.main.async {
            result(allOk)
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

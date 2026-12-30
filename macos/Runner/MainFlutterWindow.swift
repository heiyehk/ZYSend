import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.title = "ZYSend"

    let channel = FlutterMethodChannel(
      name: "com.zy.zysend/platform",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "pickFiles":
        let args = call.arguments as? [String: Any]
        let imagesOnly = (args?["imagesOnly"] as? Bool) ?? false
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if imagesOnly {
          if #available(macOS 11.0, *) {
            panel.allowedContentTypes = [.image]
          } else {
            panel.allowedFileTypes = ["jpg", "jpeg", "png", "gif", "webp", "bmp", "heic"]
          }
        }
        let response = panel.runModal()
        if response == .OK {
          result(panel.urls.map { $0.path })
        } else {
          result([String]())
        }
      case "pickDirectory":
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        let response = panel.runModal()
        if response == .OK, let url = panel.url {
          result(url.path)
        } else {
          result(nil)
        }
      case "getDeviceInfo":
        let name = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        result([
          "deviceName": name,
          "deviceModel": "macOS"
        ])
      case "copyImageToClipboard":
        let args = call.arguments as? [String: Any]
        guard let path = args?["path"] as? String,
              let image = NSImage(contentsOfFile: path) else {
          result(false)
          return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        result(pb.writeObjects([image]))
      case "copyFileToClipboard":
        let args = call.arguments as? [String: Any]
        guard let path = args?["path"] as? String else {
          result(false)
          return
        }
        let url = URL(fileURLWithPath: path) as NSURL
        let pb = NSPasteboard.general
        pb.clearContents()
        result(pb.writeObjects([url]))
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}

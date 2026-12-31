import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers
import UserNotifications

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private var registeredCategories: [String: UNNotificationCategory] = [:]
  private var dockProgressIndicator: NSProgressIndicator?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    self.setContentSize(NSSize(width: 920, height: 640))
    self.minSize = NSSize(width: 420, height: 520)
    self.center()
    self.title = "ZYSend"
    self.delegate = self

    let channel = FlutterMethodChannel(
      name: "io.github.heiyehk.zysend/platform",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    (NSApp.delegate as? AppDelegate)?.platformChannel = channel

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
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
      case "requestNotificationPermission":
        UNUserNotificationCenter.current().requestAuthorization(
          options: [.alert, .sound, .badge]
        ) { granted, _ in
          DispatchQueue.main.async {
            result(granted)
          }
        }
      case "consumePendingNotificationAction":
        let delegate = NSApp.delegate as? AppDelegate
        let pending = delegate?.pendingNotificationAction
        delegate?.pendingNotificationAction = nil
        result(pending)
      case "showNotification":
        let args = call.arguments as? [String: Any]
        self.showSystemNotification(args: args, result: result)
      case "cancelNotification":
        if let args = call.arguments as? [String: Any],
           let id = args["id"] as? String,
           !id.isEmpty {
          let center = UNUserNotificationCenter.current()
          center.removePendingNotificationRequests(withIdentifiers: [id])
          center.removeDeliveredNotifications(withIdentifiers: [id])
        }
        result(nil)
      case "updateTaskbarProgress":
        let args = call.arguments as? [String: Any]
        let state = (args?["state"] as? String) ?? "none"
        let progress = (args?["progress"] as? Int) ?? 0
        self.updateDockProgress(state: state, progress: progress)
        result(nil)
      case "bringToFront":
        if let delegate = NSApp.delegate as? AppDelegate {
          delegate.showMainWindow()
        } else {
          NSApp.activate(ignoringOtherApps: true)
          self.deminiaturize(nil)
          self.makeKeyAndOrderFront(nil)
        }
        result(nil)
      case "configureTray":
        let args = call.arguments as? [String: Any]
        if let delegate = NSApp.delegate as? AppDelegate {
          let minimize = (args?["minimizeToTrayOnClose"] as? Bool)
            ?? delegate.minimizeToTrayOnClose
          let tooltip = (args?["tooltip"] as? String) ?? "ZYSend"
          let showLabel = (args?["showLabel"] as? String) ?? "Show ZYSend"
          let quitLabel = (args?["quitLabel"] as? String) ?? "Quit ZYSend"
          delegate.configureTray(
            minimizeToTrayOnClose: minimize,
            tooltip: tooltip,
            showLabel: showLabel,
            quitLabel: quitLabel
          )
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if let delegate = NSApp.delegate as? AppDelegate,
       delegate.minimizeToTrayOnClose && !delegate.isQuitting {
      self.orderOut(nil)
      delegate.platformChannel?.invokeMethod(
        "onWindowVisibilityChanged",
        arguments: ["visible": false]
      )
      return false
    }
    return true
  }

  private func showSystemNotification(
    args: [String: Any]?,
    result: @escaping FlutterResult
  ) {
    guard let args = args,
          let id = args["id"] as? String,
          !id.isEmpty else {
      result(false)
      return
    }
    let category = (args["category"] as? String) ?? "chat_message"
    let title = (args["title"] as? String) ?? "ZYSend"
    let body = (args["body"] as? String) ?? ""
    let subText = args["subText"] as? String
    let silent = (args["silent"] as? Bool) ?? false
    let rawPayload = (args["payload"] as? [String: Any]) ?? [:]
    var payload: [String: String] = [:]
    for (key, value) in rawPayload {
      payload[key] = "\(value)"
    }
    let rawActions = (args["actions"] as? [[String: Any]]) ?? []
    var notificationActions: [UNNotificationAction] = []
    var catKeyParts: [String] = [category]
    for item in rawActions {
      guard let actId = item["id"] as? String,
            let label = item["label"] as? String,
            !actId.isEmpty,
            !label.isEmpty else {
        continue
      }
      catKeyParts.append("\(actId):\(label)")
      let options: UNNotificationActionOptions = (actId == "open") ? [.foreground] : []
      notificationActions.append(
        UNNotificationAction(identifier: actId, title: label, options: options)
      )
    }

    let center = UNUserNotificationCenter.current()
    let categoryId = "zysend_\(abs(catKeyParts.joined(separator: "|").hashValue))"
    if !notificationActions.isEmpty {
      let notifCategory = UNNotificationCategory(
        identifier: categoryId,
        actions: notificationActions,
        intentIdentifiers: [],
        options: []
      )
      registeredCategories[categoryId] = notifCategory
      center.setNotificationCategories(Set(registeredCategories.values))
    }

    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    if let subText = subText, !subText.isEmpty {
      content.subtitle = subText
    }
    if !silent {
      content.sound = .default
    }
    if !notificationActions.isEmpty {
      content.categoryIdentifier = categoryId
    }
    content.userInfo = [
      "notificationId": id,
      "payload": payload,
      "silent": silent,
    ]

    let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
    center.add(request) { error in
      DispatchQueue.main.async {
        result(error == nil)
      }
    }
  }

  private func updateDockProgress(state: String, progress: Int) {
    DispatchQueue.main.async {
      let dockTile = NSApp.dockTile
      if state == "none" {
        dockTile.contentView = nil
        self.dockProgressIndicator = nil
        dockTile.display()
        return
      }

      if self.dockProgressIndicator == nil {
        let size = dockTile.size
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        let iconView = NSImageView(frame: NSRect(origin: .zero, size: size))
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        container.addSubview(iconView)

        let barHeight: CGFloat = 14
        let inset: CGFloat = 8
        let bar = NSProgressIndicator(
          frame: NSRect(x: inset, y: inset, width: max(20, size.width - inset * 2), height: barHeight)
        )
        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 100
        container.addSubview(bar)
        dockTile.contentView = container
        self.dockProgressIndicator = bar
      }

      guard let bar = self.dockProgressIndicator else { return }
      if state == "indeterminate" {
        bar.isIndeterminate = true
        bar.startAnimation(nil)
      } else {
        bar.stopAnimation(nil)
        bar.isIndeterminate = false
        bar.doubleValue = Double(min(max(progress, 0), 100))
      }
      dockTile.display()
    }
  }
}

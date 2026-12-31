import Cocoa
import FlutterMacOS
import UserNotifications

@main
class AppDelegate: FlutterAppDelegate, UNUserNotificationCenterDelegate {
  weak var platformChannel: FlutterMethodChannel?
  var pendingNotificationAction: [String: Any]?
  private var statusItem: NSStatusItem?
  private var showMenuItem: NSMenuItem?
  private var quitMenuItem: NSMenuItem?
  var minimizeToTrayOnClose: Bool = true
  var isQuitting: Bool = false

  override func applicationDidFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = self
    setupStatusItem()
    super.applicationDidFinishLaunching(notification)
  }

  private func setupStatusItem() {
    guard statusItem == nil else { return }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = item.button {
      if let appIcon = NSApp.applicationIconImage?.copy() as? NSImage {
        appIcon.size = NSSize(width: 18, height: 18)
        button.image = appIcon
        button.imagePosition = .imageOnly
      } else {
        button.title = "ZY"
      }
      button.toolTip = "ZYSend"
    }

    let menu = NSMenu()
    let showItem = NSMenuItem(
      title: "Show ZYSend",
      action: #selector(showMainWindow),
      keyEquivalent: ""
    )
    showItem.target = self
    menu.addItem(showItem)
    menu.addItem(.separator())
    let quitItem = NSMenuItem(
      title: "Quit ZYSend",
      action: #selector(quitApp),
      keyEquivalent: "q"
    )
    quitItem.target = self
    menu.addItem(quitItem)

    item.menu = menu
    self.statusItem = item
    self.showMenuItem = showItem
    self.quitMenuItem = quitItem
  }

  func configureTray(
    minimizeToTrayOnClose: Bool,
    tooltip: String,
    showLabel: String,
    quitLabel: String
  ) {
    self.minimizeToTrayOnClose = minimizeToTrayOnClose
    if !tooltip.isEmpty {
      statusItem?.button?.toolTip = tooltip
    }
    if !showLabel.isEmpty {
      showMenuItem?.title = showLabel
    }
    if !quitLabel.isEmpty {
      quitMenuItem?.title = quitLabel
    }
  }

  @objc func showMainWindow() {
    NSApp.activate(ignoringOtherApps: true)
    if let window = mainFlutterWindow {
      window.deminiaturize(nil)
      window.makeKeyAndOrderFront(nil)
    }
    platformChannel?.invokeMethod(
      "onWindowVisibilityChanged",
      arguments: ["visible": true]
    )
  }

  @objc func quitApp() {
    isQuitting = true
    NSApp.terminate(nil)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return !minimizeToTrayOnClose || isQuitting
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    showMainWindow()
    return true
  }

  override func applicationWillTerminate(_ notification: Notification) {
    isQuitting = true
    super.applicationWillTerminate(notification)
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let silent = (notification.request.content.userInfo["silent"] as? Bool) ?? false
    if #available(macOS 11.0, *) {
      completionHandler(silent ? [.banner] : [.banner, .sound])
    } else {
      completionHandler(silent ? [.alert] : [.alert, .sound])
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    defer { completionHandler() }
    let identifier = response.actionIdentifier
    if identifier == UNNotificationDismissActionIdentifier {
      return
    }
    let userInfo = response.notification.request.content.userInfo
    let notificationId = (userInfo["notificationId"] as? String)
      ?? response.notification.request.identifier
    let payload = (userInfo["payload"] as? [String: String]) ?? [:]
    let actionId: String
    if identifier == UNNotificationDefaultActionIdentifier {
      actionId = "open"
      NSApp.activate(ignoringOtherApps: true)
      if let window = mainFlutterWindow {
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
      }
    } else {
      actionId = identifier
    }
    let event: [String: Any] = [
      "notificationId": notificationId,
      "actionId": actionId,
      "payload": payload,
    ]
    if let channel = platformChannel {
      DispatchQueue.main.async {
        channel.invokeMethod("onNotificationAction", arguments: event)
      }
    } else {
      pendingNotificationAction = event
    }
  }
}

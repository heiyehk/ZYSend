import Cocoa
import FlutterMacOS
import UserNotifications

@main
class AppDelegate: FlutterAppDelegate, UNUserNotificationCenterDelegate {
  weak var platformChannel: FlutterMethodChannel?
  var pendingNotificationAction: [String: Any]?

  override func applicationDidFinishLaunching(_ notification: Notification) {
    UNUserNotificationCenter.current().delegate = self
    super.applicationDidFinishLaunching(notification)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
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

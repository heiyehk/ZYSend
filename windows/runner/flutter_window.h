#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

#include "notifications.h"
#include "win32_window.h"

// A window that hosts a Flutter view and provides native Windows platform
// methods (file dialogs, folder opening, drag-and-drop) without external
// plugins.
class FlutterWindow : public Win32Window {
 public:
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void SetupPlatformChannel();
  void InitTrayIcon();
  void RemoveTrayIcon();
  void UpdateTrayTooltip();
  void HideToTray();
  void RestoreFromTray();
  void ShowTrayContextMenu();
  void NotifyWindowVisibility(bool visible);
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  flutter::DartProject project_;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      platform_channel_;
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
      pending_firewall_result_;
  int pending_firewall_port_ = 53318;
  WindowsNotificationManager notification_manager_;
  bool tray_initialized_ = false;
  bool minimize_to_tray_on_close_ = true;
  bool force_quit_ = false;
  bool last_reported_visible_ = true;
  UINT taskbar_created_msg_ = 0;
  HICON tray_icon_ = nullptr;
  bool tray_icon_owned_ = false;
  std::wstring tray_tooltip_ = L"ZYSend";
  std::wstring tray_show_label_ = L"Show ZYSend";
  std::wstring tray_quit_label_ = L"Quit ZYSend";
};

#endif  // RUNNER_FLUTTER_WINDOW_H_

#ifndef RUNNER_NOTIFICATIONS_H_
#define RUNNER_NOTIFICATIONS_H_

#include <shobjidl.h>
#include <windows.h>
#include <windows.ui.notifications.h>
#include <wrl/client.h>

#include <cstdint>
#include <mutex>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

struct NotificationActionSpec {
  std::string id;
  std::string label;
};

struct NotificationPayload {
  std::string id;
  std::string category;
  std::string title;
  std::string body;
  std::string sub_text;
  bool has_progress = false;
  int progress = 0;
  bool ongoing = false;
  bool silent = false;
  std::vector<NotificationActionSpec> actions;
  std::vector<std::pair<std::string, std::string>> payload;
};

struct NotificationActionCallbackData {
  std::string notification_id;
  std::string action_id;
  std::vector<std::pair<std::string, std::string>> payload;
};

class WindowsNotificationManager {
 public:
  WindowsNotificationManager() = default;
  ~WindowsNotificationManager();

  WindowsNotificationManager(const WindowsNotificationManager&) = delete;
  WindowsNotificationManager& operator=(const WindowsNotificationManager&) =
      delete;

  void Initialize(HWND hwnd, UINT action_msg_id);
  void Shutdown();

  bool ShowNotification(const NotificationPayload& req);
  void CancelNotification(const std::string& id);
  void UpdateTaskbarProgress(const std::string& state, int progress);
  void BringToFront();

 private:
  void RegisterAppUserModelId();
  bool EnsureNotifier();
  std::wstring BuildTag(const std::string& id) const;
  std::string RegisterActionToken(NotificationActionCallbackData data);
  bool UpdateProgressData(const std::wstring& tag,
                          const NotificationPayload& req);
  void TrimToastCache();

  HWND hwnd_ = nullptr;
  UINT action_msg_id_ = 0;
  bool ro_initialized_ = false;
  uint32_t sequence_number_ = 1;
  uint64_t next_token_id_ = 1;

  Microsoft::WRL::ComPtr<ITaskbarList3> taskbar_list_;
  Microsoft::WRL::ComPtr<
      ABI::Windows::UI::Notifications::IToastNotifier>
      toast_notifier_;
  std::unordered_map<
      std::wstring,
      Microsoft::WRL::ComPtr<
          ABI::Windows::UI::Notifications::IToastNotification>>
      active_toasts_;
  std::vector<std::wstring> toast_order_;
  std::unordered_map<std::wstring, bool> active_progress_tags_;

  std::mutex mutex_;
  std::unordered_map<std::string, NotificationActionCallbackData>
      pending_actions_;
  std::vector<std::string> token_order_;
};

#endif  // RUNNER_NOTIFICATIONS_H_

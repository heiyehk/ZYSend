#include "notifications.h"

#include <roapi.h>
#include <shlobj.h>
#include <windows.data.xml.dom.h>
#include <windows.foundation.collections.h>
#include <wrl/event.h>
#include <wrl/wrappers/corewrappers.h>

#include <algorithm>
#include <cstdio>
#include <memory>

namespace {

using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HString;
using Microsoft::WRL::Wrappers::HStringReference;

namespace WinNotif = ABI::Windows::UI::Notifications;
namespace WinXml = ABI::Windows::Data::Xml::Dom;
namespace WinCol = ABI::Windows::Foundation::Collections;

using ToastActivatedHandler =
    __FITypedEventHandler_2_Windows__CUI__CNotifications__CToastNotification_IInspectable;

constexpr const wchar_t kAppUserModelId[] = L"io.github.heiyehk.zysend";
constexpr const wchar_t kToastGroup[] = L"zysend";
constexpr size_t kMaxActiveToasts = 32;
constexpr size_t kMaxActionTokens = 256;

std::wstring Utf16FromUtf8Local(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  int required =
      ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, nullptr, 0);
  if (required <= 0) {
    return std::wstring();
  }
  std::wstring out(static_cast<size_t>(required), L'\0');
  int written = ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, out.data(),
                                      required);
  if (written <= 0) {
    return std::wstring();
  }
  if (!out.empty() && out.back() == L'\0') {
    out.pop_back();
  }
  return out;
}

std::string Utf8FromUtf16Local(const wchar_t* wide, unsigned int length) {
  if (wide == nullptr || length == 0) {
    return std::string();
  }
  int required = ::WideCharToMultiByte(CP_UTF8, 0, wide,
                                       static_cast<int>(length), nullptr, 0,
                                       nullptr, nullptr);
  if (required <= 0) {
    return std::string();
  }
  std::string out(static_cast<size_t>(required), '\0');
  int written = ::WideCharToMultiByte(CP_UTF8, 0, wide,
                                      static_cast<int>(length), out.data(),
                                      required, nullptr, nullptr);
  if (written <= 0) {
    return std::string();
  }
  return out;
}

std::wstring EscapeXml(const std::wstring& input) {
  std::wstring out;
  out.reserve(input.size() + 16);
  for (wchar_t ch : input) {
    switch (ch) {
      case L'&':
        out.append(L"&amp;");
        break;
      case L'<':
        out.append(L"&lt;");
        break;
      case L'>':
        out.append(L"&gt;");
        break;
      case L'"':
        out.append(L"&quot;");
        break;
      case L'\'':
        out.append(L"&apos;");
        break;
      default:
        if (ch >= 0x20 || ch == L'\n' || ch == L'\r' || ch == L'\t') {
          out.push_back(ch);
        }
        break;
    }
  }
  return out;
}

std::wstring FormatProgressValue(int progress) {
  if (progress < 0) {
    return L"indeterminate";
  }
  int clamped = std::clamp(progress, 0, 100);
  wchar_t buf[16] = {0};
  std::swprintf(buf, sizeof(buf) / sizeof(buf[0]), L"%.2f",
                static_cast<double>(clamped) / 100.0);
  return std::wstring(buf);
}

std::wstring GetExeLogoPath() {
  wchar_t exe_path[MAX_PATH] = {0};
  DWORD len = ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) {
    return std::wstring();
  }
  std::wstring dir(exe_path, len);
  size_t slash = dir.find_last_of(L"\\/");
  if (slash == std::wstring::npos) {
    return std::wstring();
  }
  dir.resize(slash + 1);
  std::wstring logo =
      dir + L"data\\flutter_assets\\assets\\images\\zysend_logo.png";
  DWORD attrs = ::GetFileAttributesW(logo.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES ||
      (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) {
    return std::wstring();
  }
  return logo;
}

HRESULT SetMapString(WinCol::IMap<HSTRING, HSTRING>* map,
                     const wchar_t* key,
                     const std::wstring& value) {
  boolean replaced = FALSE;
  return map->Insert(HStringReference(key).Get(),
                     HStringReference(value.c_str(),
                                      static_cast<UINT32>(value.size()))
                         .Get(),
                     &replaced);
}

bool PopulateNotificationData(WinNotif::INotificationData* data,
                              const NotificationPayload& req,
                              uint32_t seq_number) {
  if (data == nullptr) {
    return false;
  }
  ComPtr<WinCol::IMap<HSTRING, HSTRING>> values;
  if (FAILED(data->get_Values(&values)) || !values) {
    return false;
  }
  std::wstring title = Utf16FromUtf8Local(req.title);
  std::wstring body = Utf16FromUtf8Local(req.body);
  std::wstring status = Utf16FromUtf8Local(req.sub_text);
  std::wstring progress_str =
      FormatProgressValue(req.has_progress ? req.progress : -1);

  if (FAILED(SetMapString(values.Get(), L"progressTitle", title))) {
    return false;
  }
  if (FAILED(SetMapString(values.Get(), L"progressValue", progress_str))) {
    return false;
  }
  if (FAILED(SetMapString(values.Get(), L"progressText", body))) {
    return false;
  }
  if (FAILED(SetMapString(values.Get(), L"progressStatus", status))) {
    return false;
  }
  data->put_SequenceNumber(seq_number);
  return true;
}

}  // namespace

WindowsNotificationManager::~WindowsNotificationManager() {
  Shutdown();
}

void WindowsNotificationManager::Initialize(HWND hwnd, UINT action_msg_id) {
  hwnd_ = hwnd;
  action_msg_id_ = action_msg_id;

  RegisterAppUserModelId();

  HRESULT ro_hr = ::RoInitialize(RO_INIT_SINGLETHREADED);
  ro_initialized_ = SUCCEEDED(ro_hr);

  ComPtr<ITaskbarList3> taskbar;
  if (SUCCEEDED(::CoCreateInstance(CLSID_TaskbarList, nullptr,
                                   CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&taskbar))) &&
      taskbar) {
    if (SUCCEEDED(taskbar->HrInit())) {
      taskbar_list_ = taskbar;
    }
  }
}

void WindowsNotificationManager::Shutdown() {
  active_toasts_.clear();
  toast_order_.clear();
  active_progress_tags_.clear();
  toast_notifier_.Reset();
  taskbar_list_.Reset();

  {
    std::lock_guard<std::mutex> lock(mutex_);
    pending_actions_.clear();
    token_order_.clear();
  }

  if (ro_initialized_) {
    ::RoUninitialize();
    ro_initialized_ = false;
  }
  hwnd_ = nullptr;
}

void WindowsNotificationManager::RegisterAppUserModelId() {
  ::SetCurrentProcessExplicitAppUserModelID(kAppUserModelId);

  std::wstring key_path =
      std::wstring(L"Software\\Classes\\AppUserModelId\\") + kAppUserModelId;
  HKEY hkey = nullptr;
  LONG status = ::RegCreateKeyExW(HKEY_CURRENT_USER, key_path.c_str(), 0,
                                  nullptr, REG_OPTION_NON_VOLATILE,
                                  KEY_SET_VALUE, nullptr, &hkey, nullptr);
  if (status != ERROR_SUCCESS || hkey == nullptr) {
    return;
  }

  const wchar_t display_name[] = L"ZYSend";
  ::RegSetValueExW(
      hkey, L"DisplayName", 0, REG_SZ,
      reinterpret_cast<const BYTE*>(display_name),
      static_cast<DWORD>((wcslen(display_name) + 1) * sizeof(wchar_t)));

  std::wstring logo = GetExeLogoPath();
  if (!logo.empty()) {
    ::RegSetValueExW(hkey, L"IconUri", 0, REG_SZ,
                     reinterpret_cast<const BYTE*>(logo.c_str()),
                     static_cast<DWORD>((logo.size() + 1) * sizeof(wchar_t)));
  }

  ::RegCloseKey(hkey);
}

bool WindowsNotificationManager::EnsureNotifier() {
  if (toast_notifier_) {
    return true;
  }
  ComPtr<WinNotif::IToastNotificationManagerStatics> manager_statics;
  HRESULT hr = ::RoGetActivationFactory(
      HStringReference(
          RuntimeClass_Windows_UI_Notifications_ToastNotificationManager)
          .Get(),
      IID_PPV_ARGS(&manager_statics));
  if (FAILED(hr) || !manager_statics) {
    return false;
  }
  hr = manager_statics->CreateToastNotifierWithId(
      HStringReference(kAppUserModelId).Get(), &toast_notifier_);
  return SUCCEEDED(hr) && toast_notifier_;
}

std::wstring WindowsNotificationManager::BuildTag(const std::string& id) const {
  uint64_t hash = 14695981039346656037ULL;
  for (unsigned char ch : id) {
    hash ^= static_cast<uint64_t>(ch);
    hash *= 1099511628211ULL;
  }
  wchar_t buf[32] = {0};
  std::swprintf(buf, sizeof(buf) / sizeof(buf[0]), L"z_%016llx",
                static_cast<unsigned long long>(hash));
  return std::wstring(buf);
}

std::string WindowsNotificationManager::RegisterActionToken(
    NotificationActionCallbackData data) {
  std::lock_guard<std::mutex> lock(mutex_);
  std::string token = "t_" + std::to_string(next_token_id_++);
  pending_actions_.emplace(token, std::move(data));
  token_order_.push_back(token);
  while (token_order_.size() > kMaxActionTokens) {
    pending_actions_.erase(token_order_.front());
    token_order_.erase(token_order_.begin());
  }
  return token;
}

bool WindowsNotificationManager::UpdateProgressData(
    const std::wstring& tag,
    const NotificationPayload& req) {
  ComPtr<WinNotif::IToastNotifier2> notifier2;
  if (FAILED(toast_notifier_.As(&notifier2)) || !notifier2) {
    return false;
  }
  ComPtr<IInspectable> insp;
  HRESULT hr = ::RoActivateInstance(
      HStringReference(RuntimeClass_Windows_UI_Notifications_NotificationData)
          .Get(),
      &insp);
  if (FAILED(hr) || !insp) {
    return false;
  }
  ComPtr<WinNotif::INotificationData> data;
  if (FAILED(insp.As(&data)) || !data) {
    return false;
  }
  if (!PopulateNotificationData(data.Get(), req, ++sequence_number_)) {
    return false;
  }
  WinNotif::NotificationUpdateResult update_result =
      WinNotif::NotificationUpdateResult_Failed;
  hr = notifier2->UpdateWithTagAndGroup(
      data.Get(),
      HStringReference(tag.c_str(), static_cast<UINT32>(tag.size())).Get(),
      HStringReference(kToastGroup).Get(), &update_result);
  if (FAILED(hr) ||
      update_result == WinNotif::NotificationUpdateResult_NotificationNotFound) {
    active_progress_tags_.erase(tag);
    return false;
  }
  return update_result == WinNotif::NotificationUpdateResult_Succeeded;
}

void WindowsNotificationManager::TrimToastCache() {
  while (toast_order_.size() > kMaxActiveToasts) {
    std::wstring oldest = toast_order_.front();
    toast_order_.erase(toast_order_.begin());
    active_toasts_.erase(oldest);
  }
}

bool WindowsNotificationManager::ShowNotification(
    const NotificationPayload& req) {
  if (hwnd_ == nullptr || !EnsureNotifier()) {
    return false;
  }

  std::wstring tag = BuildTag(req.id);
  bool is_progress = req.category == "transfer_progress";
  if (is_progress && active_progress_tags_.count(tag) > 0) {
    UpdateProgressData(tag, req);
    return true;
  }

  std::string launch_token = RegisterActionToken(
      NotificationActionCallbackData{req.id, "open", req.payload});

  std::wstring xml;
  xml.reserve(1024);
  xml.append(L"<toast activationType=\"foreground\" launch=\"");
  xml.append(Utf16FromUtf8Local(launch_token));
  xml.append(L"\"");
  if (req.category == "incoming_request") {
    xml.append(L" scenario=\"reminder\"");
  }
  xml.append(L"><visual><binding template=\"ToastGeneric\">");

  if (is_progress) {
    xml.append(
        L"<progress title=\"{progressTitle}\" value=\"{progressValue}\" "
        L"valueStringOverride=\"{progressText}\" "
        L"status=\"{progressStatus}\"/>");
  } else {
    xml.append(L"<text>");
    xml.append(EscapeXml(Utf16FromUtf8Local(req.title)));
    xml.append(L"</text>");
    if (!req.body.empty()) {
      xml.append(L"<text>");
      xml.append(EscapeXml(Utf16FromUtf8Local(req.body)));
      xml.append(L"</text>");
    }
    if (!req.sub_text.empty()) {
      xml.append(L"<text placement=\"attribution\">");
      xml.append(EscapeXml(Utf16FromUtf8Local(req.sub_text)));
      xml.append(L"</text>");
    }
  }
  xml.append(L"</binding></visual>");

  if (req.silent) {
    xml.append(L"<audio silent=\"true\"/>");
  }

  if (!req.actions.empty()) {
    xml.append(L"<actions>");
    for (const auto& action : req.actions) {
      std::string act_token = RegisterActionToken(
          NotificationActionCallbackData{req.id, action.id, req.payload});
      xml.append(L"<action content=\"");
      xml.append(EscapeXml(Utf16FromUtf8Local(action.label)));
      xml.append(L"\" activationType=\"foreground\" arguments=\"");
      xml.append(Utf16FromUtf8Local(act_token));
      xml.append(L"\"/>");
    }
    xml.append(L"</actions>");
  }
  xml.append(L"</toast>");

  ComPtr<IInspectable> doc_insp;
  HRESULT hr = ::RoActivateInstance(
      HStringReference(RuntimeClass_Windows_Data_Xml_Dom_XmlDocument).Get(),
      &doc_insp);
  if (FAILED(hr) || !doc_insp) {
    return false;
  }
  ComPtr<WinXml::IXmlDocument> xml_doc;
  ComPtr<WinXml::IXmlDocumentIO> xml_io;
  if (FAILED(doc_insp.As(&xml_doc)) || FAILED(doc_insp.As(&xml_io)) ||
      !xml_doc || !xml_io) {
    return false;
  }
  hr = xml_io->LoadXml(
      HStringReference(xml.c_str(), static_cast<UINT32>(xml.size())).Get());
  if (FAILED(hr)) {
    return false;
  }

  ComPtr<WinNotif::IToastNotificationFactory> toast_factory;
  hr = ::RoGetActivationFactory(
      HStringReference(RuntimeClass_Windows_UI_Notifications_ToastNotification)
          .Get(),
      IID_PPV_ARGS(&toast_factory));
  if (FAILED(hr) || !toast_factory) {
    return false;
  }

  ComPtr<WinNotif::IToastNotification> toast;
  hr = toast_factory->CreateToastNotification(xml_doc.Get(), &toast);
  if (FAILED(hr) || !toast) {
    return false;
  }

  ComPtr<WinNotif::IToastNotification2> toast2;
  if (SUCCEEDED(toast.As(&toast2)) && toast2) {
    toast2->put_Tag(
        HStringReference(tag.c_str(), static_cast<UINT32>(tag.size())).Get());
    toast2->put_Group(HStringReference(kToastGroup).Get());
  }

  if (is_progress) {
    ComPtr<WinNotif::IToastNotification4> toast4;
    if (SUCCEEDED(toast.As(&toast4)) && toast4) {
      ComPtr<IInspectable> data_insp;
      if (SUCCEEDED(::RoActivateInstance(
              HStringReference(
                  RuntimeClass_Windows_UI_Notifications_NotificationData)
                  .Get(),
              &data_insp)) &&
          data_insp) {
        ComPtr<WinNotif::INotificationData> data;
        if (SUCCEEDED(data_insp.As(&data)) && data) {
          PopulateNotificationData(data.Get(), req, ++sequence_number_);
          toast4->put_Data(data.Get());
        }
      }
    }
  }

  EventRegistrationToken event_token{};
  HWND target_hwnd = hwnd_;
  UINT target_msg = action_msg_id_;
  auto handler = Callback<ToastActivatedHandler>(
      [this, target_hwnd, target_msg](WinNotif::IToastNotification*,
                                        IInspectable* args) -> HRESULT {
        if (args == nullptr || target_hwnd == nullptr) {
          return S_OK;
        }
        ComPtr<WinNotif::IToastActivatedEventArgs> activated_args;
        if (FAILED(args->QueryInterface(IID_PPV_ARGS(&activated_args))) ||
            !activated_args) {
          return S_OK;
        }
        HString raw_args;
        if (FAILED(activated_args->get_Arguments(raw_args.GetAddressOf()))) {
          return S_OK;
        }
        unsigned int raw_len = 0;
        const wchar_t* raw_buf = raw_args.GetRawBuffer(&raw_len);
        std::string token = Utf8FromUtf16Local(raw_buf, raw_len);

        std::unique_ptr<NotificationActionCallbackData> cb_data;
        {
          std::lock_guard<std::mutex> lock(mutex_);
          auto it = pending_actions_.find(token);
          if (it != pending_actions_.end()) {
            cb_data =
                std::make_unique<NotificationActionCallbackData>(it->second);
            pending_actions_.erase(it);
          }
        }
        if (cb_data) {
          ::PostMessageW(target_hwnd, target_msg, 0,
                         reinterpret_cast<LPARAM>(cb_data.release()));
        }
        return S_OK;
      });
  if (handler) {
    toast->add_Activated(handler.Get(), &event_token);
  }

  hr = toast_notifier_->Show(toast.Get());
  if (FAILED(hr)) {
    return false;
  }

  if (is_progress) {
    active_progress_tags_[tag] = true;
  }

  active_toasts_[tag] = toast;
  toast_order_.erase(std::remove(toast_order_.begin(), toast_order_.end(), tag),
                     toast_order_.end());
  toast_order_.push_back(tag);
  TrimToastCache();

  if (req.category == "incoming_request" && ::GetForegroundWindow() != hwnd_) {
    FLASHWINFO fw{};
    fw.cbSize = sizeof(fw);
    fw.hwnd = hwnd_;
    fw.dwFlags = FLASHW_ALL | FLASHW_TIMERNOFG;
    fw.uCount = 3;
    fw.dwTimeout = 0;
    ::FlashWindowEx(&fw);
  }

  return true;
}

void WindowsNotificationManager::CancelNotification(const std::string& id) {
  std::wstring tag = BuildTag(id);
  active_progress_tags_.erase(tag);
  active_toasts_.erase(tag);
  toast_order_.erase(std::remove(toast_order_.begin(), toast_order_.end(), tag),
                     toast_order_.end());

  ComPtr<WinNotif::IToastNotificationManagerStatics2> manager_statics2;
  HRESULT hr = ::RoGetActivationFactory(
      HStringReference(
          RuntimeClass_Windows_UI_Notifications_ToastNotificationManager)
          .Get(),
      IID_PPV_ARGS(&manager_statics2));
  if (FAILED(hr) || !manager_statics2) {
    return;
  }
  ComPtr<WinNotif::IToastNotificationHistory> history;
  if (FAILED(manager_statics2->get_History(&history)) || !history) {
    return;
  }
  history->RemoveGroupedTagWithId(
      HStringReference(tag.c_str(), static_cast<UINT32>(tag.size())).Get(),
      HStringReference(kToastGroup).Get(),
      HStringReference(kAppUserModelId).Get());
}

void WindowsNotificationManager::UpdateTaskbarProgress(
    const std::string& state,
    int progress) {
  if (!taskbar_list_ || hwnd_ == nullptr) {
    return;
  }
  if (state == "none") {
    taskbar_list_->SetProgressState(hwnd_, TBPF_NOPROGRESS);
    return;
  }
  if (state == "indeterminate") {
    taskbar_list_->SetProgressState(hwnd_, TBPF_INDETERMINATE);
    return;
  }
  if (state == "error") {
    taskbar_list_->SetProgressState(hwnd_, TBPF_ERROR);
    taskbar_list_->SetProgressValue(hwnd_, 100, 100);
    return;
  }
  int clamped = std::clamp(progress, 0, 100);
  taskbar_list_->SetProgressState(hwnd_, TBPF_NORMAL);
  taskbar_list_->SetProgressValue(hwnd_, static_cast<ULONGLONG>(clamped), 100);
}

void WindowsNotificationManager::BringToFront() {
  if (hwnd_ == nullptr) {
    return;
  }
  if (!::IsWindowVisible(hwnd_)) {
    ::ShowWindow(hwnd_, SW_SHOW);
  }
  if (::IsIconic(hwnd_)) {
    ::ShowWindow(hwnd_, SW_RESTORE);
  }
  ::SetForegroundWindow(hwnd_);
}

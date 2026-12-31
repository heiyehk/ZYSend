#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <netfw.h>
#include <oleauto.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <chrono>
#include <cwctype>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"
#include "utils.h"

namespace {

using Microsoft::WRL::ComPtr;

constexpr ULONG_PTR kCopyDataShareFiles = 0x5A595344;
constexpr UINT kMsgFirewallDone = WM_APP + 101;
constexpr UINT kMsgNotificationAction = WM_APP + 102;
constexpr UINT kMsgTrayIcon = WM_APP + 103;
constexpr UINT kTrayIconId = 1;
constexpr UINT kTrayMenuShow = 40010;
constexpr UINT kTrayMenuQuit = 40011;

std::wstring Utf16FromUtf8(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  int required =
      ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, nullptr, 0);
  if (required <= 0) {
    return std::wstring();
  }
  std::wstring result(static_cast<size_t>(required), L'\0');
  int written = ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1,
                                      result.data(), required);
  if (written <= 0) {
    return std::wstring();
  }
  if (!result.empty() && result.back() == L'\0') {
    result.pop_back();
  }
  return result;
}

std::optional<std::wstring> GetSendToShortcutPath() {
  PWSTR send_to_dir = nullptr;
  HRESULT hr =
      ::SHGetKnownFolderPath(FOLDERID_SendTo, 0, nullptr, &send_to_dir);
  if (FAILED(hr) || send_to_dir == nullptr) {
    return std::nullopt;
  }
  std::wstring path(send_to_dir);
  ::CoTaskMemFree(send_to_dir);
  if (!path.empty() && path.back() != L'\\') {
    path.push_back(L'\\');
  }
  path.append(L"ZYSend.lnk");
  return path;
}

bool IsSendToInstalled() {
  auto lnk_path = GetSendToShortcutPath();
  if (!lnk_path.has_value()) {
    return false;
  }
  DWORD attrs = ::GetFileAttributesW(lnk_path->c_str());
  return attrs != INVALID_FILE_ATTRIBUTES &&
         (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

bool SetSendToInstalled(bool enabled) {
  auto lnk_path = GetSendToShortcutPath();
  if (!lnk_path.has_value()) {
    return false;
  }
  if (!enabled) {
    if (::GetFileAttributesW(lnk_path->c_str()) == INVALID_FILE_ATTRIBUTES) {
      return true;
    }
    return ::DeleteFileW(lnk_path->c_str()) != FALSE;
  }

  wchar_t exe_path[MAX_PATH] = {0};
  DWORD exe_len = ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  if (exe_len == 0 || exe_len >= MAX_PATH) {
    return false;
  }
  std::wstring work_dir(exe_path);
  size_t last_slash = work_dir.find_last_of(L"\\/");
  if (last_slash != std::wstring::npos) {
    work_dir = work_dir.substr(0, last_slash);
  }

  ComPtr<IShellLinkW> shell_link;
  HRESULT hr = ::CoCreateInstance(CLSID_ShellLink, nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&shell_link));
  if (FAILED(hr) || !shell_link) {
    return false;
  }

  shell_link->SetPath(exe_path);
  shell_link->SetWorkingDirectory(work_dir.c_str());
  shell_link->SetIconLocation(exe_path, 0);
  shell_link->SetDescription(L"ZYSend");

  ComPtr<IPersistFile> persist_file;
  hr = shell_link.As(&persist_file);
  if (FAILED(hr) || !persist_file) {
    return false;
  }

  hr = persist_file->Save(lnk_path->c_str(), TRUE);
  return SUCCEEDED(hr);
}

std::string GetComputerNameUtf8() {
  wchar_t buf[MAX_COMPUTERNAME_LENGTH + 1] = {0};
  DWORD len = MAX_COMPUTERNAME_LENGTH + 1;
  if (::GetComputerNameW(buf, &len) && len > 0) {
    return Utf8FromUtf16(buf);
  }
  return "Windows PC";
}

std::vector<std::string> PickFilesWin32(HWND owner, bool images_only) {
  std::vector<std::string> paths;
  ComPtr<IFileOpenDialog> dialog;
  HRESULT hr = ::CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                  CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(hr) || !dialog) {
    return paths;
  }

  FILEOPENDIALOGOPTIONS options = 0;
  if (SUCCEEDED(dialog->GetOptions(&options))) {
    dialog->SetOptions(options | FOS_ALLOWMULTISELECT | FOS_FILEMUSTEXIST |
                       FOS_PATHMUSTEXIST);
  }

  if (images_only) {
    static const COMDLG_FILTERSPEC filters[] = {
        {L"Image Files",
         L"*.jpg;*.jpeg;*.png;*.gif;*.webp;*.bmp;*.heic"},
        {L"All Files", L"*.*"},
    };
    dialog->SetFileTypes(2, filters);
  }

  hr = dialog->Show(owner);
  if (FAILED(hr)) {
    return paths;
  }

  ComPtr<IShellItemArray> items;
  if (FAILED(dialog->GetResults(&items)) || !items) {
    return paths;
  }

  DWORD count = 0;
  if (FAILED(items->GetCount(&count))) {
    return paths;
  }

  for (DWORD i = 0; i < count; ++i) {
    ComPtr<IShellItem> item;
    if (SUCCEEDED(items->GetItemAt(i, &item)) && item) {
      PWSTR raw_path = nullptr;
      if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &raw_path)) &&
          raw_path != nullptr) {
        paths.push_back(Utf8FromUtf16(raw_path));
        ::CoTaskMemFree(raw_path);
      }
    }
  }
  return paths;
}

std::optional<std::string> PickDirectoryWin32(HWND owner) {
  ComPtr<IFileOpenDialog> dialog;
  HRESULT hr = ::CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                  CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(hr) || !dialog) {
    return std::nullopt;
  }

  FILEOPENDIALOGOPTIONS options = 0;
  if (SUCCEEDED(dialog->GetOptions(&options))) {
    dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_PATHMUSTEXIST);
  }

  hr = dialog->Show(owner);
  if (FAILED(hr)) {
    return std::nullopt;
  }

  ComPtr<IShellItem> item;
  if (FAILED(dialog->GetResult(&item)) || !item) {
    return std::nullopt;
  }

  PWSTR raw_path = nullptr;
  if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &raw_path)) &&
      raw_path != nullptr) {
    std::string utf8 = Utf8FromUtf16(raw_path);
    ::CoTaskMemFree(raw_path);
    return utf8;
  }
  return std::nullopt;
}

std::optional<std::string> LookupStringArg(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    const char* key) {
  const auto* map = std::get_if<flutter::EncodableMap>(call.arguments());
  if (!map) {
    return std::nullopt;
  }
  auto it = map->find(flutter::EncodableValue(key));
  if (it == map->end()) {
    return std::nullopt;
  }
  const auto* str = std::get_if<std::string>(&it->second);
  if (!str) {
    return std::nullopt;
  }
  return *str;
}

bool LookupBoolArg(const flutter::MethodCall<flutter::EncodableValue>& call,
                   const char* key,
                   bool default_value) {
  const auto* map = std::get_if<flutter::EncodableMap>(call.arguments());
  if (!map) {
    return default_value;
  }
  auto it = map->find(flutter::EncodableValue(key));
  if (it == map->end()) {
    return default_value;
  }
  const auto* value = std::get_if<bool>(&it->second);
  return value ? *value : default_value;
}

int LookupIntArg(const flutter::MethodCall<flutter::EncodableValue>& call,
                 const char* key,
                 int default_value) {
  const auto* map = std::get_if<flutter::EncodableMap>(call.arguments());
  if (!map) {
    return default_value;
  }
  auto it = map->find(flutter::EncodableValue(key));
  if (it == map->end()) {
    return default_value;
  }
  if (const auto* v32 = std::get_if<int32_t>(&it->second)) {
    return *v32;
  }
  if (const auto* v64 = std::get_if<int64_t>(&it->second)) {
    return static_cast<int>(*v64);
  }
  return default_value;
}

std::wstring ToLowerWide(std::wstring s) {
  for (wchar_t& ch : s) {
    ch = static_cast<wchar_t>(std::towlower(ch));
  }
  return s;
}

std::wstring TrimWide(const std::wstring& s) {
  size_t start = 0;
  while (start < s.size() && (s[start] == L' ' || s[start] == L'\t')) {
    ++start;
  }
  size_t end = s.size();
  while (end > start && (s[end - 1] == L' ' || s[end - 1] == L'\t')) {
    --end;
  }
  return s.substr(start, end - start);
}

std::wstring ExpandEnvWide(const std::wstring& input) {
  if (input.empty()) {
    return input;
  }
  DWORD needed = ::ExpandEnvironmentStringsW(input.c_str(), nullptr, 0);
  if (needed == 0) {
    return input;
  }
  std::wstring out(needed, L'\0');
  DWORD written = ::ExpandEnvironmentStringsW(input.c_str(), out.data(), needed);
  if (written == 0) {
    return input;
  }
  if (!out.empty() && out.back() == L'\0') {
    out.pop_back();
  }
  return out;
}

std::optional<int> ParseStrictPort(const std::wstring& text) {
  if (text.empty()) {
    return std::nullopt;
  }
  int value = 0;
  for (wchar_t ch : text) {
    if (ch < L'0' || ch > L'9') {
      return std::nullopt;
    }
    value = value * 10 + static_cast<int>(ch - L'0');
    if (value > 65535) {
      return std::nullopt;
    }
  }
  return value;
}

bool PortSpecMatches(const std::wstring& spec, int target_port) {
  size_t start = 0;
  while (start <= spec.size()) {
    size_t comma = spec.find(L',', start);
    std::wstring token = TrimWide(comma == std::wstring::npos
                                      ? spec.substr(start)
                                      : spec.substr(start, comma - start));
    if (token == L"*") {
      return true;
    }
    size_t dash = token.find(L'-');
    if (dash != std::wstring::npos) {
      auto lo = ParseStrictPort(TrimWide(token.substr(0, dash)));
      auto hi = ParseStrictPort(TrimWide(token.substr(dash + 1)));
      if (lo.has_value() && hi.has_value() &&
          target_port >= *lo && target_port <= *hi) {
        return true;
      }
    } else {
      auto exact = ParseStrictPort(token);
      if (exact.has_value() && *exact == target_port) {
        return true;
      }
    }
    if (comma == std::wstring::npos) {
      break;
    }
    start = comma + 1;
  }
  return false;
}

std::wstring GetCurrentExePathWide() {
  wchar_t exe_path[MAX_PATH] = {0};
  DWORD exe_len = ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  if (exe_len == 0 || exe_len >= MAX_PATH) {
    return std::wstring();
  }
  return std::wstring(exe_path, exe_len);
}

flutter::EncodableMap CheckWindowsFirewall(int port) {
  bool allowed = false;
  bool firewall_enabled = false;
  bool is_public = false;

  ComPtr<INetFwPolicy2> policy;
  HRESULT hr = ::CoCreateInstance(__uuidof(NetFwPolicy2), nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&policy));
  if (SUCCEEDED(hr) && policy) {
    long active_profiles = 0;
    if (SUCCEEDED(policy->get_CurrentProfileTypes(&active_profiles))) {
      is_public = (active_profiles & NET_FW_PROFILE2_PUBLIC) != 0;
      long enabled_active = 0;
      const long profile_flags[3] = {
          NET_FW_PROFILE2_DOMAIN,
          NET_FW_PROFILE2_PRIVATE,
          NET_FW_PROFILE2_PUBLIC,
      };
      for (long flag : profile_flags) {
        if ((active_profiles & flag) == 0) {
          continue;
        }
        VARIANT_BOOL is_on = VARIANT_FALSE;
        if (SUCCEEDED(policy->get_FirewallEnabled(
                static_cast<NET_FW_PROFILE_TYPE2>(flag), &is_on)) &&
            is_on == VARIANT_TRUE) {
          enabled_active |= flag;
        }
      }

      if (enabled_active == 0) {
        firewall_enabled = false;
        allowed = true;
      } else {
        firewall_enabled = true;
        std::wstring self_exe_lower = ToLowerWide(GetCurrentExePathWide());
        ComPtr<INetFwRules> rules;
        if (SUCCEEDED(policy->get_Rules(&rules)) && rules) {
          ComPtr<IUnknown> raw_enum;
          if (SUCCEEDED(rules->get__NewEnum(&raw_enum)) && raw_enum) {
            ComPtr<IEnumVARIANT> iter;
            if (SUCCEEDED(raw_enum.As(&iter)) && iter) {
              VARIANT var;
              ::VariantInit(&var);
              ULONG fetched = 0;
              while (iter->Next(1, &var, &fetched) == S_OK && fetched == 1) {
                if (var.vt == VT_DISPATCH && var.pdispVal != nullptr) {
                  ComPtr<INetFwRule> rule;
                  if (SUCCEEDED(var.pdispVal->QueryInterface(
                          IID_PPV_ARGS(&rule))) &&
                      rule) {
                    VARIANT_BOOL enabled = VARIANT_FALSE;
                    NET_FW_RULE_DIRECTION dir = NET_FW_RULE_DIR_OUT;
                    NET_FW_ACTION action = NET_FW_ACTION_BLOCK;
                    long rule_profiles = 0;
                    if (SUCCEEDED(rule->get_Enabled(&enabled)) &&
                        enabled == VARIANT_TRUE &&
                        SUCCEEDED(rule->get_Direction(&dir)) &&
                        dir == NET_FW_RULE_DIR_IN &&
                        SUCCEEDED(rule->get_Action(&action)) &&
                        action == NET_FW_ACTION_ALLOW &&
                        SUCCEEDED(rule->get_Profiles(&rule_profiles)) &&
                        (rule_profiles & enabled_active) == enabled_active) {
                      bool matched = false;
                      BSTR app_name = nullptr;
                      if (SUCCEEDED(rule->get_ApplicationName(&app_name)) &&
                          app_name != nullptr) {
                        std::wstring app_lower =
                            ToLowerWide(ExpandEnvWide(std::wstring(app_name)));
                        ::SysFreeString(app_name);
                        if (!self_exe_lower.empty() &&
                            app_lower == self_exe_lower) {
                          matched = true;
                        }
                      }
                      if (!matched) {
                        long proto = 0;
                        if (SUCCEEDED(rule->get_Protocol(&proto)) &&
                            (proto == NET_FW_IP_PROTOCOL_TCP ||
                             proto == NET_FW_IP_PROTOCOL_ANY)) {
                          BSTR local_ports = nullptr;
                          if (SUCCEEDED(rule->get_LocalPorts(&local_ports)) &&
                              local_ports != nullptr) {
                            std::wstring port_spec(local_ports);
                            ::SysFreeString(local_ports);
                            if (PortSpecMatches(port_spec, port)) {
                              matched = true;
                            }
                          }
                        }
                      }
                      if (matched) {
                        allowed = true;
                        ::VariantClear(&var);
                        break;
                      }
                    }
                  }
                }
                ::VariantClear(&var);
              }
            }
          }
        }
      }
    }
  }

  flutter::EncodableMap map;
  map[flutter::EncodableValue("allowed")] = flutter::EncodableValue(allowed);
  map[flutter::EncodableValue("firewallEnabled")] =
      flutter::EncodableValue(firewall_enabled);
  map[flutter::EncodableValue("isPublicProfile")] =
      flutter::EncodableValue(is_public);
  return map;
}

struct ScopedClipboard {
  bool opened = false;
  explicit ScopedClipboard(HWND owner) : opened(::OpenClipboard(owner) != FALSE) {}
  ~ScopedClipboard() {
    if (opened) {
      ::CloseClipboard();
    }
  }
  ScopedClipboard(const ScopedClipboard&) = delete;
  ScopedClipboard& operator=(const ScopedClipboard&) = delete;
};

std::optional<std::wstring> CreateClipboardTempPngPath() {
  wchar_t temp_dir[MAX_PATH] = {0};
  DWORD len = ::GetTempPathW(MAX_PATH, temp_dir);
  if (len == 0 || len >= MAX_PATH) {
    return std::nullopt;
  }
  std::wstring dir(temp_dir, len);
  if (!dir.empty() && dir.back() != L'\\') {
    dir.push_back(L'\\');
  }
  dir.append(L"ZYSend\\clipboard");
  ::SHCreateDirectoryExW(nullptr, dir.c_str(), nullptr);

  auto now_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                    std::chrono::system_clock::now().time_since_epoch())
                    .count();
  dir.push_back(L'\\');
  dir.append(L"paste_");
  dir.append(std::to_wstring(now_ms));
  dir.append(L".png");
  return dir;
}

bool WriteBytesToFile(const std::wstring& path, const void* data, size_t size) {
  if (data == nullptr || size == 0) {
    return false;
  }
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr,
                              CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return false;
  }
  const auto* ptr = static_cast<const unsigned char*>(data);
  size_t remaining = size;
  bool ok = true;
  while (remaining > 0) {
    DWORD chunk = remaining > 0x10000000 ? 0x10000000
                                         : static_cast<DWORD>(remaining);
    DWORD written = 0;
    if (!::WriteFile(file, ptr, chunk, &written, nullptr) || written == 0) {
      ok = false;
      break;
    }
    ptr += written;
    remaining -= written;
  }
  ::CloseHandle(file);
  if (!ok) {
    ::DeleteFileW(path.c_str());
  }
  return ok;
}

bool SaveHBitmapAsPng(HBITMAP hbitmap, const std::wstring& out_path) {
  if (hbitmap == nullptr) {
    return false;
  }
  ComPtr<IWICImagingFactory> factory;
  HRESULT hr = ::CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&factory));
  if (FAILED(hr) || !factory) {
    return false;
  }

  ComPtr<IWICBitmap> wic_bitmap;
  hr = factory->CreateBitmapFromHBITMAP(hbitmap, nullptr, WICBitmapIgnoreAlpha,
                                        &wic_bitmap);
  if (FAILED(hr) || !wic_bitmap) {
    return false;
  }

  ComPtr<IWICStream> stream;
  hr = factory->CreateStream(&stream);
  if (FAILED(hr) || !stream) {
    return false;
  }
  hr = stream->InitializeFromFilename(out_path.c_str(), GENERIC_WRITE);
  if (FAILED(hr)) {
    return false;
  }

  ComPtr<IWICBitmapEncoder> encoder;
  hr = factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder);
  if (FAILED(hr) || !encoder) {
    return false;
  }
  hr = encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache);
  if (FAILED(hr)) {
    return false;
  }

  ComPtr<IWICBitmapFrameEncode> frame;
  ComPtr<IPropertyBag2> props;
  hr = encoder->CreateNewFrame(&frame, &props);
  if (FAILED(hr) || !frame) {
    return false;
  }
  hr = frame->Initialize(props.Get());
  if (FAILED(hr)) {
    return false;
  }

  UINT width = 0;
  UINT height = 0;
  hr = wic_bitmap->GetSize(&width, &height);
  if (FAILED(hr) || width == 0 || height == 0) {
    return false;
  }
  hr = frame->SetSize(width, height);
  if (FAILED(hr)) {
    return false;
  }
  WICPixelFormatGUID pixel_format = GUID_WICPixelFormat32bppBGRA;
  hr = frame->SetPixelFormat(&pixel_format);
  if (FAILED(hr)) {
    return false;
  }
  hr = frame->WriteSource(wic_bitmap.Get(), nullptr);
  if (FAILED(hr)) {
    return false;
  }
  hr = frame->Commit();
  if (FAILED(hr)) {
    return false;
  }
  hr = encoder->Commit();
  return SUCCEEDED(hr);
}

bool CopyImageToClipboardWin32(HWND owner, const std::wstring& path) {
  ComPtr<IWICImagingFactory> factory;
  HRESULT hr = ::CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&factory));
  if (FAILED(hr) || !factory) {
    return false;
  }

  ComPtr<IWICBitmapDecoder> decoder;
  hr = factory->CreateDecoderFromFilename(path.c_str(), nullptr, GENERIC_READ,
                                          WICDecodeMetadataCacheOnDemand,
                                          &decoder);
  if (FAILED(hr) || !decoder) {
    return false;
  }

  ComPtr<IWICBitmapFrameDecode> frame;
  hr = decoder->GetFrame(0, &frame);
  if (FAILED(hr) || !frame) {
    return false;
  }

  ComPtr<IWICFormatConverter> converter;
  hr = factory->CreateFormatConverter(&converter);
  if (FAILED(hr) || !converter) {
    return false;
  }
  hr = converter->Initialize(frame.Get(), GUID_WICPixelFormat32bppBGRA,
                             WICBitmapDitherTypeNone, nullptr, 0.0,
                             WICBitmapPaletteTypeCustom);
  if (FAILED(hr)) {
    return false;
  }

  UINT width = 0;
  UINT height = 0;
  hr = converter->GetSize(&width, &height);
  if (FAILED(hr) || width == 0 || height == 0 || width > 16384 ||
      height > 16384) {
    return false;
  }

  const size_t row_bytes = static_cast<size_t>(width) * 4u;
  const size_t image_bytes = row_bytes * static_cast<size_t>(height);
  if (image_bytes == 0 || image_bytes > 256u * 1024u * 1024u) {
    return false;
  }

  std::vector<BYTE> top_down(image_bytes);
  hr = converter->CopyPixels(nullptr, static_cast<UINT>(row_bytes),
                             static_cast<UINT>(image_bytes), top_down.data());
  if (FAILED(hr)) {
    return false;
  }

  HGLOBAL h_dib =
      ::GlobalAlloc(GMEM_MOVEABLE, sizeof(BITMAPINFOHEADER) + image_bytes);
  if (h_dib == nullptr) {
    return false;
  }
  void* dib_mem = ::GlobalLock(h_dib);
  if (dib_mem == nullptr) {
    ::GlobalFree(h_dib);
    return false;
  }
  auto* bih = static_cast<BITMAPINFOHEADER*>(dib_mem);
  ::ZeroMemory(bih, sizeof(BITMAPINFOHEADER));
  bih->biSize = sizeof(BITMAPINFOHEADER);
  bih->biWidth = static_cast<LONG>(width);
  bih->biHeight = static_cast<LONG>(height);
  bih->biPlanes = 1;
  bih->biBitCount = 32;
  bih->biCompression = BI_RGB;
  bih->biSizeImage = static_cast<DWORD>(image_bytes);
  auto* dst_pixels =
      reinterpret_cast<BYTE*>(dib_mem) + sizeof(BITMAPINFOHEADER);
  for (UINT y = 0; y < height; ++y) {
    const BYTE* src_row = top_down.data() + static_cast<size_t>(y) * row_bytes;
    BYTE* dst_row =
        dst_pixels + static_cast<size_t>(height - 1 - y) * row_bytes;
    ::CopyMemory(dst_row, src_row, row_bytes);
  }
  ::GlobalUnlock(h_dib);

  // Also encode PNG bytes for modern apps that preserve transparency.
  HGLOBAL h_png = nullptr;
  ComPtr<IStream> mem_stream;
  if (SUCCEEDED(::CreateStreamOnHGlobal(nullptr, TRUE, &mem_stream)) &&
      mem_stream) {
    ComPtr<IWICBitmapEncoder> encoder;
    if (SUCCEEDED(factory->CreateEncoder(GUID_ContainerFormatPng, nullptr,
                                         &encoder)) &&
        encoder &&
        SUCCEEDED(encoder->Initialize(mem_stream.Get(),
                                      WICBitmapEncoderNoCache))) {
      ComPtr<IWICBitmapFrameEncode> out_frame;
      ComPtr<IPropertyBag2> props;
      if (SUCCEEDED(encoder->CreateNewFrame(&out_frame, &props)) && out_frame &&
          SUCCEEDED(out_frame->Initialize(props.Get())) &&
          SUCCEEDED(out_frame->SetSize(width, height))) {
        WICPixelFormatGUID png_fmt = GUID_WICPixelFormat32bppBGRA;
        if (SUCCEEDED(out_frame->SetPixelFormat(&png_fmt)) &&
            SUCCEEDED(out_frame->WriteSource(converter.Get(), nullptr)) &&
            SUCCEEDED(out_frame->Commit()) && SUCCEEDED(encoder->Commit())) {
          STATSTG st{};
          if (SUCCEEDED(mem_stream->Stat(&st, STATFLAG_NONAME)) &&
              st.cbSize.QuadPart > 0 &&
              st.cbSize.QuadPart <= 128ull * 1024ull * 1024ull) {
            LARGE_INTEGER zero{};
            if (SUCCEEDED(
                    mem_stream->Seek(zero, STREAM_SEEK_SET, nullptr))) {
              const SIZE_T png_size = static_cast<SIZE_T>(st.cbSize.QuadPart);
              HGLOBAL candidate = ::GlobalAlloc(GMEM_MOVEABLE, png_size);
              if (candidate != nullptr) {
                void* png_mem = ::GlobalLock(candidate);
                ULONG read_bytes = 0;
                if (png_mem != nullptr &&
                    SUCCEEDED(mem_stream->Read(
                        png_mem, static_cast<ULONG>(png_size), &read_bytes)) &&
                    read_bytes == static_cast<ULONG>(png_size)) {
                  ::GlobalUnlock(candidate);
                  h_png = candidate;
                } else {
                  if (png_mem != nullptr) {
                    ::GlobalUnlock(candidate);
                  }
                  ::GlobalFree(candidate);
                }
              }
            }
          }
        }
      }
    }
  }

  ScopedClipboard clip(owner);
  if (!clip.opened) {
    ::GlobalFree(h_dib);
    if (h_png != nullptr) {
      ::GlobalFree(h_png);
    }
    return false;
  }

  ::EmptyClipboard();
  bool ok = false;
  if (::SetClipboardData(CF_DIB, h_dib) != nullptr) {
    ok = true;
  } else {
    ::GlobalFree(h_dib);
  }
  if (h_png != nullptr) {
    UINT png_format = ::RegisterClipboardFormatW(L"PNG");
    if (png_format != 0 && ::SetClipboardData(png_format, h_png) != nullptr) {
      ok = true;
    } else {
      ::GlobalFree(h_png);
    }
  }
  return ok;
}

bool CopyFileToClipboardWin32(HWND owner, const std::wstring& path) {
  DWORD attrs = ::GetFileAttributesW(path.c_str());
  if (attrs == INVALID_FILE_ATTRIBUTES) {
    return false;
  }
  const SIZE_T total_bytes =
      sizeof(DROPFILES) + (path.size() + 2u) * sizeof(wchar_t);
  HGLOBAL h_drop = ::GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, total_bytes);
  if (h_drop == nullptr) {
    return false;
  }
  void* mem = ::GlobalLock(h_drop);
  if (mem == nullptr) {
    ::GlobalFree(h_drop);
    return false;
  }
  auto* df = static_cast<DROPFILES*>(mem);
  df->pFiles = sizeof(DROPFILES);
  df->fWide = TRUE;
  auto* dst = reinterpret_cast<wchar_t*>(reinterpret_cast<BYTE*>(mem) +
                                         sizeof(DROPFILES));
  ::CopyMemory(dst, path.c_str(), path.size() * sizeof(wchar_t));
  ::GlobalUnlock(h_drop);

  ScopedClipboard clip(owner);
  if (!clip.opened) {
    ::GlobalFree(h_drop);
    return false;
  }
  ::EmptyClipboard();
  if (::SetClipboardData(CF_HDROP, h_drop) == nullptr) {
    ::GlobalFree(h_drop);
    return false;
  }
  return true;
}

flutter::EncodableMap ReadClipboardWin32(HWND owner) {
  flutter::EncodableMap result;
  result[flutter::EncodableValue("type")] = flutter::EncodableValue("empty");

  ScopedClipboard clip(owner);
  if (!clip.opened) {
    return result;
  }

  // 1. Copied files from Explorer (CF_HDROP)
  if (::IsClipboardFormatAvailable(CF_HDROP)) {
    HANDLE data = ::GetClipboardData(CF_HDROP);
    if (data != nullptr) {
      HDROP hdrop = reinterpret_cast<HDROP>(data);
      UINT count = ::DragQueryFileW(hdrop, 0xFFFFFFFF, nullptr, 0);
      flutter::EncodableList paths;
      for (UINT i = 0; i < count; ++i) {
        UINT len = ::DragQueryFileW(hdrop, i, nullptr, 0);
        if (len == 0) {
          continue;
        }
        std::wstring buf(static_cast<size_t>(len) + 1, L'\0');
        UINT written = ::DragQueryFileW(hdrop, i, buf.data(), len + 1);
        if (written > 0) {
          buf.resize(written);
          paths.emplace_back(Utf8FromUtf16(buf.c_str()));
        }
      }
      if (!paths.empty()) {
        result[flutter::EncodableValue("type")] =
            flutter::EncodableValue("files");
        result[flutter::EncodableValue("paths")] =
            flutter::EncodableValue(paths);
        return result;
      }
    }
  }

  // 2. Raw PNG format (modern browsers / Snipping Tool)
  UINT png_format = ::RegisterClipboardFormatW(L"PNG");
  if (png_format != 0 && ::IsClipboardFormatAvailable(png_format)) {
    HANDLE data = ::GetClipboardData(png_format);
    if (data != nullptr) {
      SIZE_T size = ::GlobalSize(data);
      const void* ptr = ::GlobalLock(data);
      if (ptr != nullptr && size > 0) {
        auto out_path = CreateClipboardTempPngPath();
        bool saved = out_path.has_value() &&
                     WriteBytesToFile(*out_path, ptr, static_cast<size_t>(size));
        ::GlobalUnlock(data);
        if (saved) {
          flutter::EncodableList paths;
          paths.emplace_back(Utf8FromUtf16(out_path->c_str()));
          result[flutter::EncodableValue("type")] =
              flutter::EncodableValue("files");
          result[flutter::EncodableValue("paths")] =
              flutter::EncodableValue(paths);
          return result;
        }
      } else if (ptr != nullptr) {
        ::GlobalUnlock(data);
      }
    }
  }

  // 3. Bitmap image (screenshots / Paint / legacy apps)
  if (::IsClipboardFormatAvailable(CF_BITMAP)) {
    HBITMAP hbmp = reinterpret_cast<HBITMAP>(::GetClipboardData(CF_BITMAP));
    if (hbmp != nullptr) {
      auto out_path = CreateClipboardTempPngPath();
      if (out_path.has_value() && SaveHBitmapAsPng(hbmp, *out_path)) {
        flutter::EncodableList paths;
        paths.emplace_back(Utf8FromUtf16(out_path->c_str()));
        result[flutter::EncodableValue("type")] =
            flutter::EncodableValue("files");
        result[flutter::EncodableValue("paths")] =
            flutter::EncodableValue(paths);
        return result;
      }
    }
  }

  // 4. Plain Unicode text
  if (::IsClipboardFormatAvailable(CF_UNICODETEXT)) {
    HANDLE data = ::GetClipboardData(CF_UNICODETEXT);
    if (data != nullptr) {
      const wchar_t* text_ptr =
          static_cast<const wchar_t*>(::GlobalLock(data));
      if (text_ptr != nullptr) {
        std::string utf8 = Utf8FromUtf16(text_ptr);
        ::GlobalUnlock(data);
        if (!utf8.empty()) {
          result[flutter::EncodableValue("type")] =
              flutter::EncodableValue("text");
          result[flutter::EncodableValue("text")] =
              flutter::EncodableValue(utf8);
          return result;
        }
      }
    }
  }

  return result;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  SetupPlatformChannel();
  taskbar_created_msg_ = ::RegisterWindowMessageW(L"TaskbarCreated");
  InitTrayIcon();
  notification_manager_.Initialize(GetHandle(), kMsgNotificationAction);
  ::DragAcceptFiles(GetHandle(), TRUE);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetupPlatformChannel() {
  platform_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "io.github.heiyehk.zysend/platform",
          &flutter::StandardMethodCodec::GetInstance());

  platform_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HandleMethodCall(call, std::move(result));
      });
}

void FlutterWindow::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();

  if (method == "pickFiles") {
    bool images_only = LookupBoolArg(call, "imagesOnly", false);
    auto picked = PickFilesWin32(GetHandle(), images_only);
    flutter::EncodableList list;
    list.reserve(picked.size());
    for (const auto& path : picked) {
      list.emplace_back(path);
    }
    result->Success(flutter::EncodableValue(list));
    return;
  }

  if (method == "pickDirectory") {
    auto dir = PickDirectoryWin32(GetHandle());
    if (dir.has_value()) {
      result->Success(flutter::EncodableValue(*dir));
    } else {
      result->Success();
    }
    return;
  }

  if (method == "openTarget") {
    auto target = LookupStringArg(call, "target");
    if (!target.has_value() || target->empty()) {
      result->Error("INVALID_ARGS", "target is required");
      return;
    }
    std::wstring wtarget = Utf16FromUtf8(*target);
    HINSTANCE res = ::ShellExecuteW(GetHandle(), L"open", wtarget.c_str(),
                                    nullptr, nullptr, SW_SHOWNORMAL);
    if (reinterpret_cast<INT_PTR>(res) > 32) {
      result->Success(flutter::EncodableValue(true));
    } else {
      result->Error("OPEN_ERROR", "Failed to open target");
    }
    return;
  }

  if (method == "revealInFolder") {
    auto path = LookupStringArg(call, "path");
    if (!path.has_value() || path->empty()) {
      result->Error("INVALID_ARGS", "path is required");
      return;
    }
    std::wstring wparams = L"/select,\"" + Utf16FromUtf8(*path) + L"\"";
    HINSTANCE res = ::ShellExecuteW(GetHandle(), L"open", L"explorer.exe",
                                    wparams.c_str(), nullptr, SW_SHOWNORMAL);
    if (reinterpret_cast<INT_PTR>(res) > 32) {
      result->Success(flutter::EncodableValue(true));
    } else {
      result->Error("OPEN_ERROR", "Failed to reveal file in Explorer");
    }
    return;
  }

  if (method == "getDeviceInfo") {
    flutter::EncodableMap map;
    map[flutter::EncodableValue("deviceName")] =
        flutter::EncodableValue(GetComputerNameUtf8());
    map[flutter::EncodableValue("deviceModel")] =
        flutter::EncodableValue("Windows PC");
    result->Success(flutter::EncodableValue(map));
    return;
  }

  if (method == "isSendToInstalled") {
    result->Success(flutter::EncodableValue(IsSendToInstalled()));
    return;
  }

  if (method == "setSendToInstalled") {
    bool enabled = LookupBoolArg(call, "enabled", false);
    if (SetSendToInstalled(enabled)) {
      result->Success(flutter::EncodableValue(enabled));
    } else {
      result->Error("SENDTO_ERROR", "Failed to update Windows SendTo shortcut");
    }
    return;
  }

  if (method == "readClipboard") {
    result->Success(flutter::EncodableValue(ReadClipboardWin32(GetHandle())));
    return;
  }

  if (method == "copyImageToClipboard") {
    auto path = LookupStringArg(call, "path");
    if (!path.has_value() || path->empty()) {
      result->Success(flutter::EncodableValue(false));
      return;
    }
    std::wstring wpath = Utf16FromUtf8(*path);
    result->Success(
        flutter::EncodableValue(CopyImageToClipboardWin32(GetHandle(), wpath)));
    return;
  }

  if (method == "copyFileToClipboard") {
    auto path = LookupStringArg(call, "path");
    if (!path.has_value() || path->empty()) {
      result->Success(flutter::EncodableValue(false));
      return;
    }
    std::wstring wpath = Utf16FromUtf8(*path);
    result->Success(
        flutter::EncodableValue(CopyFileToClipboardWin32(GetHandle(), wpath)));
    return;
  }

  if (method == "checkFirewallStatus") {
    int port = LookupIntArg(call, "port", 53318);
    if (port < 1024 || port > 65535) {
      port = 53318;
    }
    result->Success(flutter::EncodableValue(CheckWindowsFirewall(port)));
    return;
  }

  if (method == "allowFirewall") {
    if (pending_firewall_result_) {
      result->Error("BUSY", "Firewall configuration already in progress");
      return;
    }
    int port = LookupIntArg(call, "port", 53318);
    if (port < 1024 || port > 65535) {
      port = 53318;
    }
    std::wstring exe_path = GetCurrentExePathWide();
    std::wstring port_str = std::to_wstring(port);
    std::wstring params =
        L"/c netsh advfirewall firewall delete rule name=\"ZYSend\" >nul 2>&1"
        L" & netsh advfirewall firewall delete rule name=\"ZYSend TCP\" >nul 2>&1"
        L" & netsh advfirewall firewall delete rule name=\"ZYSend UDP\" >nul 2>&1";
    if (!exe_path.empty()) {
      params.append(
          L" & netsh advfirewall firewall add rule name=\"ZYSend\" dir=in action=allow program=\"");
      params.append(exe_path);
      params.append(L"\" profile=any enable=yes");
    }
    params.append(
        L" & netsh advfirewall firewall add rule name=\"ZYSend TCP\" dir=in action=allow protocol=TCP localport=");
    params.append(port_str);
    params.append(L" profile=any enable=yes");
    params.append(
        L" & netsh advfirewall firewall add rule name=\"ZYSend UDP\" dir=in action=allow protocol=UDP localport=");
    params.append(port_str);
    params.append(L" profile=any enable=yes");

    SHELLEXECUTEINFOW sei{};
    sei.cbSize = sizeof(sei);
    sei.fMask = SEE_MASK_NOCLOSEPROCESS;
    sei.hwnd = GetHandle();
    sei.lpVerb = L"runas";
    sei.lpFile = L"cmd.exe";
    sei.lpParameters = params.c_str();
    sei.nShow = SW_HIDE;

    if (!::ShellExecuteExW(&sei)) {
      DWORD err = ::GetLastError();
      auto map = CheckWindowsFirewall(port);
      map[flutter::EncodableValue("ok")] = flutter::EncodableValue(false);
      map[flutter::EncodableValue("cancelled")] =
          flutter::EncodableValue(err == ERROR_CANCELLED);
      result->Success(flutter::EncodableValue(map));
      return;
    }

    if (sei.hProcess == nullptr) {
      auto map = CheckWindowsFirewall(port);
      bool allowed = false;
      auto it = map.find(flutter::EncodableValue("allowed"));
      if (it != map.end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) {
          allowed = *b;
        }
      }
      map[flutter::EncodableValue("ok")] = flutter::EncodableValue(allowed);
      map[flutter::EncodableValue("cancelled")] =
          flutter::EncodableValue(false);
      result->Success(flutter::EncodableValue(map));
      return;
    }

    pending_firewall_result_ = std::move(result);
    pending_firewall_port_ = port;
    HWND hwnd = GetHandle();
    HANDLE hproc = sei.hProcess;
    std::thread([hwnd, hproc]() {
      ::WaitForSingleObject(hproc, 15000);
      DWORD code = 1;
      ::GetExitCodeProcess(hproc, &code);
      ::CloseHandle(hproc);
      ::PostMessageW(hwnd, kMsgFirewallDone, code == 0 ? 1 : 0, 0);
    }).detach();
    return;
  }

  if (method == "requestNotificationPermission") {
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "consumePendingNotificationAction") {
    result->Success();
    return;
  }

  if (method == "showNotification") {
    NotificationPayload payload;
    const auto* map = std::get_if<flutter::EncodableMap>(call.arguments());
    if (map == nullptr) {
      result->Success(flutter::EncodableValue(false));
      return;
    }
    payload.id = LookupStringArg(call, "id").value_or("");
    payload.category = LookupStringArg(call, "category").value_or("chat_message");
    payload.title = LookupStringArg(call, "title").value_or("ZYSend");
    payload.body = LookupStringArg(call, "body").value_or("");
    payload.sub_text = LookupStringArg(call, "subText").value_or("");
    payload.ongoing = LookupBoolArg(call, "ongoing", false);
    payload.silent = LookupBoolArg(call, "silent", false);

    auto prog_it = map->find(flutter::EncodableValue("progress"));
    if (prog_it != map->end()) {
      if (const auto* v32 = std::get_if<int32_t>(&prog_it->second)) {
        payload.has_progress = true;
        payload.progress = *v32;
      } else if (const auto* v64 = std::get_if<int64_t>(&prog_it->second)) {
        payload.has_progress = true;
        payload.progress = static_cast<int>(*v64);
      }
    }

    auto act_it = map->find(flutter::EncodableValue("actions"));
    if (act_it != map->end()) {
      if (const auto* list = std::get_if<flutter::EncodableList>(&act_it->second)) {
        for (const auto& item : *list) {
          const auto* act_map = std::get_if<flutter::EncodableMap>(&item);
          if (act_map == nullptr) {
            continue;
          }
          std::string act_id;
          std::string act_label;
          auto id_it = act_map->find(flutter::EncodableValue("id"));
          if (id_it != act_map->end()) {
            if (const auto* s = std::get_if<std::string>(&id_it->second)) {
              act_id = *s;
            }
          }
          auto lbl_it = act_map->find(flutter::EncodableValue("label"));
          if (lbl_it != act_map->end()) {
            if (const auto* s = std::get_if<std::string>(&lbl_it->second)) {
              act_label = *s;
            }
          }
          if (!act_id.empty() && !act_label.empty()) {
            payload.actions.push_back(NotificationActionSpec{act_id, act_label});
          }
        }
      }
    }

    auto data_it = map->find(flutter::EncodableValue("payload"));
    if (data_it != map->end()) {
      if (const auto* pmap = std::get_if<flutter::EncodableMap>(&data_it->second)) {
        for (const auto& kv : *pmap) {
          const auto* k = std::get_if<std::string>(&kv.first);
          const auto* v = std::get_if<std::string>(&kv.second);
          if (k != nullptr && v != nullptr) {
            payload.payload.emplace_back(*k, *v);
          }
        }
      }
    }

    if (payload.id.empty()) {
      result->Success(flutter::EncodableValue(false));
      return;
    }
    bool ok = notification_manager_.ShowNotification(payload);
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  if (method == "cancelNotification") {
    auto id = LookupStringArg(call, "id");
    if (id.has_value() && !id->empty()) {
      notification_manager_.CancelNotification(*id);
    }
    result->Success();
    return;
  }

  if (method == "updateTaskbarProgress") {
    std::string state = LookupStringArg(call, "state").value_or("none");
    int progress = LookupIntArg(call, "progress", 0);
    notification_manager_.UpdateTaskbarProgress(state, progress);
    result->Success();
    return;
  }

  if (method == "bringToFront") {
    RestoreFromTray();
    result->Success();
    return;
  }

  if (method == "configureTray") {
    minimize_to_tray_on_close_ =
        LookupBoolArg(call, "minimizeToTrayOnClose", minimize_to_tray_on_close_);
    auto tooltip = LookupStringArg(call, "tooltip");
    if (tooltip.has_value() && !tooltip->empty()) {
      tray_tooltip_ = Utf16FromUtf8(*tooltip);
    }
    auto show_label = LookupStringArg(call, "showLabel");
    if (show_label.has_value() && !show_label->empty()) {
      tray_show_label_ = Utf16FromUtf8(*show_label);
    }
    auto quit_label = LookupStringArg(call, "quitLabel");
    if (quit_label.has_value() && !quit_label->empty()) {
      tray_quit_label_ = Utf16FromUtf8(*quit_label);
    }
    if (!tray_initialized_) {
      InitTrayIcon();
    } else {
      UpdateTrayTooltip();
    }
    result->Success();
    return;
  }

  result->NotImplemented();
}

void FlutterWindow::InitTrayIcon() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr || tray_initialized_) {
    return;
  }
  if (tray_icon_ == nullptr) {
    HINSTANCE hinst = ::GetModuleHandleW(nullptr);
    int cx = ::GetSystemMetrics(SM_CXSMICON);
    int cy = ::GetSystemMetrics(SM_CYSMICON);
    HANDLE loaded = ::LoadImageW(hinst, MAKEINTRESOURCEW(IDI_APP_ICON),
                                 IMAGE_ICON, cx, cy, LR_DEFAULTCOLOR);
    if (loaded != nullptr) {
      tray_icon_ = static_cast<HICON>(loaded);
      tray_icon_owned_ = true;
    } else {
      tray_icon_ = ::LoadIconW(hinst, MAKEINTRESOURCEW(IDI_APP_ICON));
      tray_icon_owned_ = false;
    }
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  nid.uCallbackMessage = kMsgTrayIcon;
  nid.hIcon = tray_icon_;
  ::wcsncpy_s(nid.szTip, tray_tooltip_.c_str(), _TRUNCATE);
  if (::Shell_NotifyIconW(NIM_ADD, &nid) != FALSE) {
    tray_initialized_ = true;
  }
}

void FlutterWindow::RemoveTrayIcon() {
  if (tray_initialized_) {
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(nid);
    nid.hWnd = GetHandle();
    nid.uID = kTrayIconId;
    ::Shell_NotifyIconW(NIM_DELETE, &nid);
    tray_initialized_ = false;
  }
  if (tray_icon_ != nullptr && tray_icon_owned_) {
    ::DestroyIcon(tray_icon_);
  }
  tray_icon_ = nullptr;
  tray_icon_owned_ = false;
}

void FlutterWindow::UpdateTrayTooltip() {
  HWND hwnd = GetHandle();
  if (!tray_initialized_ || hwnd == nullptr) {
    return;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(nid);
  nid.hWnd = hwnd;
  nid.uID = kTrayIconId;
  nid.uFlags = NIF_TIP;
  ::wcsncpy_s(nid.szTip, tray_tooltip_.c_str(), _TRUNCATE);
  ::Shell_NotifyIconW(NIM_MODIFY, &nid);
}

void FlutterWindow::NotifyWindowVisibility(bool visible) {
  if (last_reported_visible_ == visible) {
    return;
  }
  last_reported_visible_ = visible;
  if (!platform_channel_) {
    return;
  }
  try {
    flutter::EncodableMap args;
    args[flutter::EncodableValue("visible")] =
        flutter::EncodableValue(visible);
    platform_channel_->InvokeMethod(
        "onWindowVisibilityChanged",
        std::make_unique<flutter::EncodableValue>(args));
  } catch (...) {
    // Keep noexcept safety when invoked from WndProc.
  }
}

void FlutterWindow::HideToTray() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  ::ShowWindow(hwnd, SW_HIDE);
  NotifyWindowVisibility(false);
}

void FlutterWindow::RestoreFromTray() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  if (!::IsWindowVisible(hwnd)) {
    ::ShowWindow(hwnd, SW_SHOW);
  }
  if (::IsIconic(hwnd)) {
    ::ShowWindow(hwnd, SW_RESTORE);
  }
  ::SetForegroundWindow(hwnd);
  NotifyWindowVisibility(true);
}

void FlutterWindow::ShowTrayContextMenu() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }
  ::AppendMenuW(menu, MF_STRING, kTrayMenuShow, tray_show_label_.c_str());
  ::SetMenuDefaultItem(menu, kTrayMenuShow, FALSE);
  ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  ::AppendMenuW(menu, MF_STRING, kTrayMenuQuit, tray_quit_label_.c_str());

  POINT pt{};
  ::GetCursorPos(&pt);
  ::SetForegroundWindow(hwnd);
  UINT cmd = static_cast<UINT>(
      ::TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_RETURNCMD | TPM_NONOTIFY,
                       pt.x, pt.y, 0, hwnd, nullptr));
  ::PostMessageW(hwnd, WM_NULL, 0, 0);
  ::DestroyMenu(menu);

  if (cmd == kTrayMenuShow) {
    RestoreFromTray();
  } else if (cmd == kTrayMenuQuit) {
    force_quit_ = true;
    RemoveTrayIcon();
    ::DestroyWindow(hwnd);
  }
}

void FlutterWindow::OnDestroy() {
  RemoveTrayIcon();
  pending_firewall_result_.reset();
  notification_manager_.Shutdown();
  platform_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  if (taskbar_created_msg_ != 0 && message == taskbar_created_msg_) {
    tray_initialized_ = false;
    InitTrayIcon();
    return 0;
  }

  switch (message) {
    case WM_CLOSE:
      if (minimize_to_tray_on_close_ && !force_quit_ && tray_initialized_) {
        HideToTray();
        return 0;
      }
      break;
    case WM_SHOWWINDOW:
      if (lparam == 0) {
        NotifyWindowVisibility(wparam != FALSE);
      }
      break;
    case kMsgTrayIcon: {
      UINT ev = LOWORD(lparam);
      if (ev == WM_LBUTTONUP || ev == WM_LBUTTONDBLCLK) {
        RestoreFromTray();
        return 0;
      }
      if (ev == WM_RBUTTONUP || ev == WM_CONTEXTMENU) {
        ShowTrayContextMenu();
        return 0;
      }
      return 0;
    }
    case kMsgNotificationAction: {
      std::unique_ptr<NotificationActionCallbackData> cb(
          reinterpret_cast<NotificationActionCallbackData*>(lparam));
      if (cb) {
        try {
          if (cb->action_id == "open") {
            RestoreFromTray();
          }
          if (platform_channel_) {
            flutter::EncodableMap payload_map;
            for (const auto& kv : cb->payload) {
              payload_map[flutter::EncodableValue(kv.first)] =
                  flutter::EncodableValue(kv.second);
            }
            flutter::EncodableMap event;
            event[flutter::EncodableValue("notificationId")] =
                flutter::EncodableValue(cb->notification_id);
            event[flutter::EncodableValue("actionId")] =
                flutter::EncodableValue(cb->action_id);
            event[flutter::EncodableValue("payload")] =
                flutter::EncodableValue(payload_map);
            platform_channel_->InvokeMethod(
                "onNotificationAction",
                std::make_unique<flutter::EncodableValue>(event));
          }
        } catch (...) {
          // Keep noexcept contract on window procedure.
        }
      }
      return 0;
    }
    case kMsgFirewallDone: {
      if (pending_firewall_result_) {
        auto res = std::move(pending_firewall_result_);
        try {
          auto map = CheckWindowsFirewall(pending_firewall_port_);
          bool allowed = false;
          auto it = map.find(flutter::EncodableValue("allowed"));
          if (it != map.end()) {
            if (const auto* b = std::get_if<bool>(&it->second)) {
              allowed = *b;
            }
          }
          map[flutter::EncodableValue("ok")] =
              flutter::EncodableValue(wparam != 0 || allowed);
          map[flutter::EncodableValue("cancelled")] =
              flutter::EncodableValue(false);
          res->Success(flutter::EncodableValue(map));
        } catch (...) {
          res->Error("FIREWALL_ERROR", "Failed to verify firewall status");
        }
      }
      return 0;
    }
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
    case WM_COPYDATA: {
      const auto* cds = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
      if (cds != nullptr && cds->dwData == kCopyDataShareFiles &&
          cds->lpData != nullptr && cds->cbData > 0) {
        try {
          std::string payload(static_cast<const char*>(cds->lpData),
                              cds->cbData);
          flutter::EncodableList list;
          size_t start = 0;
          while (start < payload.size()) {
            size_t end = payload.find('\n', start);
            std::string line = (end == std::string::npos)
                                   ? payload.substr(start)
                                   : payload.substr(start, end - start);
            if (!line.empty() && line.back() == '\r') {
              line.pop_back();
            }
            if (!line.empty()) {
              list.emplace_back(line);
            }
            if (end == std::string::npos) {
              break;
            }
            start = end + 1;
          }
          if (!list.empty() && platform_channel_) {
            platform_channel_->InvokeMethod(
                "onIncomingSharePaths",
                std::make_unique<flutter::EncodableValue>(list));
          }
        } catch (...) {
          // Keep noexcept contract on window procedure.
        }
        return TRUE;
      }
      break;
    }
    case WM_DROPFILES: {
      HDROP hdrop = reinterpret_cast<HDROP>(wparam);
      try {
        UINT count = ::DragQueryFileW(hdrop, 0xFFFFFFFF, nullptr, 0);
        flutter::EncodableList list;
        for (UINT i = 0; i < count; ++i) {
          UINT len = ::DragQueryFileW(hdrop, i, nullptr, 0);
          if (len == 0) {
            continue;
          }
          std::wstring buf(static_cast<size_t>(len) + 1, L'\0');
          UINT written = ::DragQueryFileW(hdrop, i, buf.data(), len + 1);
          if (written > 0) {
            buf.resize(written);
            list.emplace_back(Utf8FromUtf16(buf.c_str()));
          }
        }
        if (!list.empty() && platform_channel_) {
          platform_channel_->InvokeMethod(
              "onFilesDropped",
              std::make_unique<flutter::EncodableValue>(list));
        }
      } catch (...) {
        // Keep noexcept contract on window procedure.
      }
      ::DragFinish(hdrop);
      return 0;
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

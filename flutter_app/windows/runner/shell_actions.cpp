#include "shell_actions.h"

#include <shlobj.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include "app_links.h"
#include "system_controls.h"
#include "resource.h"

namespace {
using flutter::EncodableMap;
using flutter::EncodableValue;
using Channel = flutter::MethodChannel<EncodableValue>;
constexpr char kChannel[] = "maprisma/settings/shell";
constexpr UINT kIconId = 51;

std::wstring Field(const EncodableMap& args, const char* key) {
  auto it = args.find(EncodableValue(key));
  if (it == args.end()) return {};
  const auto* text = std::get_if<std::string>(&it->second);
  if (!text || text->empty() || text->find('\0') != std::string::npos || text->size() > 32767) return {};
  const int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
      text->c_str(), -1, nullptr, 0);
  if (count < 2) return {};
  std::wstring value(count, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text->c_str(), -1,
                      value.data(), count);
  value.pop_back();
  return value;
}

LinkState Shortcut(const EncodableMap& args, bool desktop, const std::string& action) {
  PWSTR home = nullptr;
  if (FAILED(SHGetKnownFolderPath(desktop ? FOLDERID_Desktop : FOLDERID_Programs,
                                 KF_FLAG_DEFAULT, nullptr, &home))) {
    return LinkState::failed;
  }
  const std::wstring folder(home);
  CoTaskMemFree(home);
  return ManageLink(folder, Field(args, "title"), Field(args, "target"), action);
}

NOTIFYICONDATAW Notice(HWND window) {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window;
  data.uID = kIconId;
  return data;
}

bool Notify(HWND window, const std::wstring& text) {
  if (text.empty()) return false;
  auto data = Notice(window);
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data.uCallbackMessage = kUpdateNotice;
  data.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(data.szTip, L"Maprisma Settings");
  ClearUpdateNotice(window);
  if (!Shell_NotifyIconW(NIM_ADD, &data)) return false;
  data.uFlags |= NIF_INFO;
  data.dwInfoFlags = NIIF_INFO | NIIF_NOSOUND | NIIF_RESPECT_QUIET_TIME;
  wcscpy_s(data.szInfoTitle, L"Maprisma Settings");
  wcsncpy_s(data.szInfo, text.c_str(), _TRUNCATE);
  if (Shell_NotifyIconW(NIM_MODIFY, &data)) return true;
  ClearUpdateNotice(window);
  return false;
}
}  // namespace

void ClearUpdateNotice(HWND window) {
  auto data = Notice(window);
  Shell_NotifyIconW(NIM_DELETE, &data);
}

void HandleUpdateNotice(HWND window, WPARAM id, LPARAM event, flutter::BinaryMessenger* messenger) {
  if (id != kIconId) return;
  if (event == NIN_BALLOONTIMEOUT) {
    ClearUpdateNotice(window);
    return;
  }
  if (event != NIN_BALLOONUSERCLICK && event != WM_LBUTTONUP) return;
  if (IsIconic(window) || !IsWindowVisible(window)) ShowWindow(window, SW_RESTORE);
  SetForegroundWindow(window);
  ClearUpdateNotice(window);
  Channel(messenger, kChannel, &flutter::StandardMethodCodec::GetInstance())
      .InvokeMethod("showUpdates", nullptr);
}

void RegisterShellActions(flutter::BinaryMessenger* messenger, HWND window) {
  Channel channel(messenger, kChannel, &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([window](const auto& call, auto result) {
    const auto& method = call.method_name();
    const auto* args = call.arguments() ? std::get_if<EncodableMap>(call.arguments()) : nullptr;
    if (method == "clear") {
      ClearUpdateNotice(window);
      result->Success();
    } else if (method == "notify" && args) {
      result->Success(EncodableValue(Notify(window, Field(*args, "text"))));
    } else if (args && (method == "status" || method == "create" || method == "remove")) {
      const auto location = Field(*args, "location");
      if (location != L"desktop" && location != L"start") {
        result->Error("shortcut", "Unknown location");
        return;
      }
      RunWindowsTask(window, std::move(result), [values = *args, location, method] {
        const HRESULT hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
        if (FAILED(hr)) return EncodableValue(static_cast<int>(LinkState::failed));
        const auto state = Shortcut(values, location == L"desktop", method);
        CoUninitialize();
        return EncodableValue(static_cast<int>(state));
      });
    } else {
      result->NotImplemented();
    }
  });
}

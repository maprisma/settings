#include "tray_host.h"
#include <shellapi.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <map>
#include <string>
#include <vector>

namespace {
using V = flutter::EncodableValue;
using List = flutter::EncodableList;
using Channel = flutter::MethodChannel<V>;
std::unique_ptr<Channel> tray;
constexpr UINT kTray = WM_APP + 82;
const UINT restarted = RegisterWindowMessageW(L"TaskbarCreated");
struct App {
  std::wstring path;
  std::wstring title;
  bool radio;
};
std::map<int, App> apps;

std::wstring Wide(const std::string& value) {
  const int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                        value.c_str(), -1, nullptr, 0);
  if (!count) return {};
  std::wstring out(count, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.c_str(), -1,
                      out.data(), count);
  out.pop_back();
  return out;
}

bool Icon(HWND window, int id, const App* app) {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window;
  data.uID = static_cast<UINT>(id);
  if (!app) return Shell_NotifyIconW(NIM_DELETE, &data) != FALSE;
  data.uCallbackMessage = kTray;
  data.uFlags = NIF_ICON | NIF_TIP | NIF_MESSAGE;
  wcsncpy_s(data.szTip, app->title.c_str(), _TRUNCATE);
  SHFILEINFOW info{};
  if (!SHGetFileInfoW(app->path.c_str(), 0, &info, sizeof(info),
                      SHGFI_ICON | SHGFI_SMALLICON)) return false;
  data.hIcon = info.hIcon;
  const bool ok = Shell_NotifyIconW(NIM_MODIFY, &data) ||
                  Shell_NotifyIconW(NIM_ADD, &data);
  DestroyIcon(info.hIcon);
  return ok;
}

// Scope actions to the exact managed executable, including its install folder.
struct Search {
  const std::wstring& path;
  HWND found = nullptr;
};
BOOL CALLBACK Match(HWND hwnd, LPARAM arg) {
  if (GetWindow(hwnd, GW_OWNER) || (GetWindowLongPtrW(hwnd, GWL_EXSTYLE) & WS_EX_TOOLWINDOW))
    return TRUE;
  auto& search = *reinterpret_cast<Search*>(arg);
  DWORD pid = 0;
  GetWindowThreadProcessId(hwnd, &pid);
  HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!process) return TRUE;
  wchar_t file[32768];
  DWORD size = static_cast<DWORD>(std::size(file));
  const bool match = QueryFullProcessImageNameW(process, 0, file, &size) &&
                     _wcsicmp(file, search.path.c_str()) == 0;
  CloseHandle(process);
  if (!match || !GetWindowTextLengthW(hwnd)) return TRUE;
  search.found = hwnd;
  return !IsWindowVisible(hwnd);
}

void Reveal(HWND target) {
  ShowWindowAsync(target, IsIconic(target) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(target);
}

int Menu(HWND window, const List& labels) {
  HMENU menu = CreatePopupMenu();
  if (!menu) return -1;
  for (size_t i = 0; i < labels.size(); ++i) {
    const auto* label = std::get_if<std::string>(&labels[i]);
    if (!label) continue;
    if (label->empty()) {
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    } else {
      auto text = Wide(*label);
      for (size_t pos = 0; (pos = text.find(L'&', pos)) != std::wstring::npos; pos += 2)
        text.insert(pos, 1, L'&');
      AppendMenuW(menu, MF_STRING, i + 1, text.c_str());
    }
  }
  POINT point{};
  GetCursorPos(&point);
  SetForegroundWindow(window);
  const int command = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
                                     point.x, point.y, 0, window, nullptr);
  PostMessageW(window, WM_NULL, 0, 0);
  DestroyMenu(menu);
  return command - 1;
}

std::string Action(HWND window, const App& app, const std::string& action) {
  if (action == "settings") {
    Reveal(window);
    return "ok";
  }
  Search search{app.path};
  EnumWindows(Match, reinterpret_cast<LPARAM>(&search));
  HWND target = search.found;
  if (!target) return "absent";
  if (action == "open") {
    Reveal(target);
    return "ok";
  }
  if (action == "close") return PostMessageW(target, WM_CLOSE, 0, 0) ? "ok" : "failed";
  if (!app.radio || action.size() > 256) return "failed";
  COPYDATASTRUCT data{0x4D525431, static_cast<DWORD>(action.size()),
                      const_cast<char*>(action.data())};
  DWORD_PTR reply = 0;
  if (SendMessageTimeoutW(target, WM_COPYDATA, reinterpret_cast<WPARAM>(window),
                          reinterpret_cast<LPARAM>(&data), SMTO_ABORTIFHUNG | SMTO_BLOCK,
                          1200, &reply) && reply == TRUE) return "ok";
  Reveal(target);
  return "unsupported";
}
}  // namespace

bool TrayMessage(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
  if (message == WM_DESTROY) {
    for (const auto& entry : apps) Icon(window, entry.first, nullptr);
    apps.clear();
    tray.reset();
  } else if (restarted && message == restarted) {
    for (const auto& entry : apps) Icon(window, entry.first, &entry.second);
  } else if (message == kTray && tray) {
    const int id = static_cast<int>(wparam);
    if (!apps.count(id)) return true;
    if (lparam == WM_LBUTTONUP || lparam == WM_RBUTTONUP) {
      SetForegroundWindow(window);
      tray->InvokeMethod(lparam == WM_LBUTTONUP ? "open" : "menu",
                         std::make_unique<V>(id));
    }
    return true;
  }
  return false;
}

void RegisterTray(flutter::BinaryMessenger* messenger, HWND window) {
  tray = std::make_unique<Channel>(messenger, "maprisma/settings/tray",
                                   &flutter::StandardMethodCodec::GetInstance());
  tray->SetMethodCallHandler([window](const auto& call, auto result) {
    const auto* args = call.arguments() ? std::get_if<List>(call.arguments()) : nullptr;
    if (!args || args->empty()) return result->Error("arguments");
    const auto* id = std::get_if<int>(&args->front());
    if (!id || *id < 100 || *id > 199) return result->Error("id");
    const auto method = call.method_name();
    if (method == "add" && args->size() == 4) {
      const auto* path = std::get_if<std::string>(&args->at(1));
      const auto* title = std::get_if<std::string>(&args->at(2));
      const auto* radio = std::get_if<bool>(&args->at(3));
      if (!path || !title || !radio) return result->Error("app");
      App app{Wide(*path), Wide(*title), *radio};
      const bool ok = Icon(window, *id, &app);
      if (ok) apps[*id] = app;
      return result->Success(V(ok));
    }
    if (method == "remove") {
      Icon(window, *id, nullptr);
      apps.erase(*id);
      return result->Success();
    }
    if (!apps.count(*id)) return result->Error("missing");
    if (method == "hide") {
      ShowWindow(window, SW_HIDE);
      return result->Success();
    }
    if (args->size() == 2) {
      if (method == "menu") {
        if (const auto* labels = std::get_if<List>(&args->at(1)))
          return result->Success(V(Menu(window, *labels)));
      } else if (method == "action") {
        if (const auto* action = std::get_if<std::string>(&args->at(1)))
          return result->Success(V(Action(window, apps.at(*id), *action)));
      }
    }
    result->NotImplemented();
  });
}

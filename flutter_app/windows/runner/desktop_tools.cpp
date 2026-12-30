#include "desktop_tools.h"
#include "preset_layout.h"
#include "utils.h"
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <map>
#include <set>
#include <string>

namespace {
using V = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using List = flutter::EncodableList;
using Channel = flutter::MethodChannel<V>;
std::unique_ptr<Channel> channel;
std::map<int,int> keys;
constexpr UINT_PTR kRevert = 0x4D50;
std::wstring pending;
DEVMODEW previous{};
unsigned restoreAttempts = 0;
bool Restore(HWND window) {
  if (pending.empty()) return true;
  const bool restored =
      ChangeDisplaySettingsExW(pending.c_str(), &previous, nullptr, 0, nullptr)
          == DISP_CHANGE_SUCCESSFUL ||
      ChangeDisplaySettingsExW(pending.c_str(), nullptr, nullptr, 0, nullptr)
          == DISP_CHANGE_SUCCESSFUL;
  KillTimer(window,kRevert);
  if (!restored) {
    // Keep the original mode for an explicit retry or final window cleanup.
    if (++restoreAttempts < 4) SetTimer(window,kRevert,1000,nullptr);
    return false;
  }
  pending.clear();
  return true;
}

bool Bind(HWND window,int id,int chord) {
  if (id < 1 || id > 100) return false;
  const auto old = keys.find(id);
  if (old != keys.end() && old->second == chord) return true;
  if (chord) {
    for (const auto& entry : keys) {
      if (entry.second == chord) return false;
    }
    const UINT mods = chord >> 8;
    const UINT key = chord & 255;
    if ((mods != 3 && mods != 6 && mods != 7) ||
        key < 'A' || key > 'Z') return false;
    // Register the new combination before releasing the old one.
    if (!RegisterHotKey(window,chord,mods | MOD_NOREPEAT,key)) return false;
  }
  if (old != keys.end()) {
    UnregisterHotKey(window,old->second);
    keys.erase(old);
  }
  if (chord) keys[id] = chord;
  return true;
}

List Displays() {
  List displays;
  DISPLAY_DEVICEW device{};
  device.cb = sizeof(device);
  for (DWORD i=0; EnumDisplayDevicesW(nullptr,i,&device,0); ++i) {
    if (!(device.StateFlags & DISPLAY_DEVICE_ACTIVE)) continue;
    DEVMODEW current{};
    current.dmSize = sizeof(current);
    if (!EnumDisplaySettingsW(device.DeviceName,ENUM_CURRENT_SETTINGS,&current)) continue;
    List modes;
    std::set<std::pair<DWORD,DWORD>> seen;
    DEVMODEW mode{};
    mode.dmSize = sizeof(mode);
    for (DWORD j=0; EnumDisplaySettingsW(device.DeviceName,j,&mode); ++j) {
      if (mode.dmBitsPerPel != current.dmBitsPerPel ||
          mode.dmDisplayFrequency != current.dmDisplayFrequency ||
          mode.dmDisplayOrientation != current.dmDisplayOrientation ||
          mode.dmDisplayFlags != current.dmDisplayFlags ||
          !seen.emplace(mode.dmPelsWidth,mode.dmPelsHeight).second) continue;
      modes.emplace_back(static_cast<int>(j));
      modes.emplace_back(std::to_string(mode.dmPelsWidth)+" x "+std::to_string(mode.dmPelsHeight));
    }
    displays.emplace_back(Map{
      {V("name"),V(Utf8FromUtf16(device.DeviceName))},
      {V("mode"),V(std::to_string(current.dmPelsWidth)+" x "+std::to_string(current.dmPelsHeight))},
      {V("hz"),V(static_cast<int>(current.dmDisplayFrequency))},
      {V("modes"),V(modes)}});
  }
  return displays;
}

bool Display(HWND window,const std::string& name,int index) {
  if (!pending.empty() || index < 0) return false;
  DISPLAY_DEVICEW device{};
  device.cb = sizeof(device);
  for (DWORD i=0; EnumDisplayDevicesW(nullptr,i,&device,0); ++i) {
    if (!(device.StateFlags & DISPLAY_DEVICE_ACTIVE) || name != Utf8FromUtf16(device.DeviceName)) continue;
    DEVMODEW mode{};
    mode.dmSize = sizeof(mode);
    previous.dmSize = sizeof(previous);
    if (!EnumDisplaySettingsW(device.DeviceName,ENUM_CURRENT_SETTINGS,&previous) ||
        !EnumDisplaySettingsW(device.DeviceName,index,&mode)) return false;
    DEVMODEW next = previous;
    next.dmPelsWidth = mode.dmPelsWidth;
    next.dmPelsHeight = mode.dmPelsHeight;
    next.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY | DM_BITSPERPEL;
    if (ChangeDisplaySettingsExW(device.DeviceName,&next,nullptr,CDS_TEST,nullptr) != DISP_CHANGE_SUCCESSFUL ||
        !SetTimer(window,kRevert,15000,nullptr)) return false;
    restoreAttempts = 0;
    pending = device.DeviceName;
    if (ChangeDisplaySettingsExW(device.DeviceName,&next,nullptr,0,nullptr) == DISP_CHANGE_SUCCESSFUL) return true;
    Restore(window);
    return false;
  }
  return false;
}

bool Keep(HWND window) {
  if (pending.empty() || restoreAttempts != 0) return false;
  DEVMODEW current{};
  current.dmSize = sizeof(current);
  if (!EnumDisplaySettingsW(pending.c_str(),ENUM_CURRENT_SETTINGS,&current) ||
      ChangeDisplaySettingsExW(pending.c_str(),&current,nullptr,CDS_UPDATEREGISTRY,nullptr)
      != DISP_CHANGE_SUCCESSFUL) return false;
  KillTimer(window,kRevert);
  pending.clear();
  return true;
}
}  // namespace

bool DesktopMessage(HWND window, UINT message, WPARAM wparam) {
  if (message == WM_TIMER && wparam == kRevert) {
    Restore(window);
    return true;
  }
  if (message == WM_HOTKEY && channel) {
    for (const auto& entry : keys) {
      if (static_cast<WPARAM>(entry.second) == wparam) {
        channel->InvokeMethod("launch",std::make_unique<V>(entry.first));
        return true;
      }
    }
  }
  if (message == WM_DESTROY) {
    Restore(window);
    for (const auto& entry : keys) UnregisterHotKey(window,entry.second);
    keys.clear();
    channel.reset();
  }
  return false;
}

void RegisterDesktopTools(flutter::BinaryMessenger* messenger, HWND window) {
  channel = std::make_unique<Channel>(messenger,"maprisma/settings/desktop",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([window](const auto& call,auto result) {
    const auto& method = call.method_name();
    const auto* arg = call.arguments();
    const auto* num = arg ? std::get_if<int>(arg) : nullptr;
    const auto* list = arg ? std::get_if<List>(arg) : nullptr;
    const UINT flags = SPIF_UPDATEINIFILE | SPIF_SENDCHANGE;
    bool ok = false;
    if (method == "presetDesktop") {
      result->Success(V(CurrentWorkspace()));
      return;
    }
    if (method == "presetLayout" && list && list->size() == 6) {
      auto layout = std::get_if<std::string>(&list->at(0));
      auto cap = std::get_if<int>(&list->at(1));
      auto split = std::get_if<double>(&list->at(2));
      auto gap = std::get_if<int>(&list->at(3));
      auto device = std::get_if<std::string>(&list->at(4));
      auto scope = std::get_if<std::string>(&list->at(5));
      result->Success(V(layout && cap && split && gap && device && scope
          ? ApplyWorkspaceLayout(*layout,*cap,*split,*gap,*device,*scope) : -1));
      return;
    }
    if (method == "read") {
      Map values;
      UINT value = 0;
      if (SystemParametersInfoW(SPI_GETMOUSESPEED,0,&value,0)) values[V("mouse")] = V(static_cast<int>(value));
      if (SystemParametersInfoW(SPI_GETKEYBOARDSPEED,0,&value,0)) values[V("keyboard")] = V(static_cast<int>(value));
      if (SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION,0,&value,0)) values[V("animation")] = V(value != 0);
      values[V("screens")] = V(Displays());
      BYTE alpha = 255;
      DWORD options = 0;
      if (!GetLayeredWindowAttributes(window,nullptr,&alpha,&options)) alpha = 255;
      values[V("opacity")] = V(static_cast<int>(alpha));
      result->Success(V(values));
      return;
    }
    if (method == "bind" && list && list->size()==2) {
      const auto* id = std::get_if<int>(&list->at(0));
      const auto* chord = std::get_if<int>(&list->at(1));
      ok = id && chord && Bind(window,*id,*chord);
    } else if (method == "display" && list && list->size()==2) {
      const auto* name = std::get_if<std::string>(&list->at(0));
      const auto* index = std::get_if<int>(&list->at(1));
      ok = name && index && Display(window,*name,*index);
    } else if (method == "keep") ok = Keep(window);
    else if (method == "restore") ok = Restore(window);
    else if (method == "mouse" && num && *num>=1 && *num<=20)
      ok = SystemParametersInfoW(SPI_SETMOUSESPEED,0,reinterpret_cast<void*>(static_cast<INT_PTR>(*num)),flags)!=0;
    else if (method == "keyboard" && num && *num>=0 && *num<=31)
      ok = SystemParametersInfoW(SPI_SETKEYBOARDSPEED,*num,nullptr,flags)!=0;
    else if (method == "animation" && num && (*num==0 || *num==1))
      ok = SystemParametersInfoW(SPI_SETCLIENTAREAANIMATION,0,reinterpret_cast<void*>(static_cast<INT_PTR>(*num)),flags)!=0;
    else if (method == "opacity" && num && *num>=190 && *num<=255) {
      const auto style = GetWindowLongPtrW(window,GWL_EXSTYLE);
      SetWindowLongPtrW(window,GWL_EXSTYLE,style | WS_EX_LAYERED);
      ok = SetLayeredWindowAttributes(window,0,static_cast<BYTE>(*num),LWA_ALPHA)!=0;
      if (!ok || *num==255) SetWindowLongPtrW(window,GWL_EXSTYLE,style & ~static_cast<LONG_PTR>(WS_EX_LAYERED));
    }
    result->Success(V(ok));
  });
}

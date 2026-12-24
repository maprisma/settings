#include "system_controls.h"

#include <windows.h>
#include <future>
#include <thread>
#include <cstring>
#include <bluetoothapis.h>
#include <wlanapi.h>
#include "utils.h"
#include <mmdeviceapi.h>
#include <endpointvolume.h>
#include <propsys.h>
#include <initguid.h>
#include <functiondiscoverykeys_devpkey.h>
#include <wrl/client.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

namespace {
using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

ComPtr<IAudioEndpointVolume> DefaultOutput() {
  ComPtr<IMMDeviceEnumerator> devices;
  ComPtr<IMMDevice> device;
  ComPtr<IAudioEndpointVolume> output;
  if (SUCCEEDED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                 CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&devices))) &&
      SUCCEEDED(devices->GetDefaultAudioEndpoint(eRender, eMultimedia, &device))) {
    device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr,
                     reinterpret_cast<void**>(output.GetAddressOf()));
  }
  return output;
}

EncodableMap Snapshot(IAudioEndpointVolume* audio) {
  EncodableMap values;
  MEMORYSTATUSEX memory{};
  memory.dwLength = sizeof(memory);
  if (GlobalMemoryStatusEx(&memory)) {
    values[EncodableValue("memory")] =
        EncodableValue(static_cast<int64_t>(memory.ullTotalPhys));
  }
  wchar_t windows[MAX_PATH]{};
  const auto length = GetWindowsDirectoryW(windows, MAX_PATH);
  ULARGE_INTEGER available{};
  ULARGE_INTEGER capacity{};
  if (length && length < MAX_PATH &&
      GetDiskFreeSpaceExW(windows, &available, &capacity, nullptr)) {
    values[EncodableValue("free")] =
        EncodableValue(static_cast<int64_t>(available.QuadPart));
    values[EncodableValue("capacity")] =
        EncodableValue(static_cast<int64_t>(capacity.QuadPart));
  }
  float level = 0;
  BOOL muted = FALSE;
  if (audio && SUCCEEDED(audio->GetMasterVolumeLevelScalar(&level)) &&
      SUCCEEDED(audio->GetMute(&muted))) {
    values[EncodableValue("volume")] = EncodableValue(static_cast<double>(level));
    values[EncodableValue("muted")] = EncodableValue(muted != FALSE);
  }
  return values;
}
EncodableMap HardwareStatus() {
  EncodableMap result;
  SYSTEM_POWER_STATUS power{};
  if (GetSystemPowerStatus(&power)) {
    if (power.ACLineStatus <= 1) {
      result[EncodableValue("plugged")] = EncodableValue(power.ACLineStatus == 1);
    }
    if (power.BatteryLifePercent <= 100 && !(power.BatteryFlag & 128)) {
      result[EncodableValue("battery")] = EncodableValue(static_cast<int>(power.BatteryLifePercent));
      result[EncodableValue("saver")] = EncodableValue(power.SystemStatusFlag == 1);
      result[EncodableValue("charging")] = EncodableValue((power.BatteryFlag & 8) != 0);
    }
  }
  return result;
}

// These components are optional on Windows Server.
class SystemLibrary {
 public:
  explicit SystemLibrary(const wchar_t* name)
      : module_(LoadLibraryExW(name, nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32)) {}
  ~SystemLibrary() { if (module_) FreeLibrary(module_); }
  template <typename T>
  T Lookup(const char* name) const {
    FARPROC address = module_ ? GetProcAddress(module_, name) : nullptr;
    T fn = nullptr;
    static_assert(sizeof(fn) == sizeof(address));
    std::memcpy(&fn, &address, sizeof(fn));
    return fn;
  }
 private:
  HMODULE module_;
};

EncodableMap Radios() {
  SystemLibrary network(L"wlanapi.dll");
  SystemLibrary bluetooth(L"bthprops.cpl");
  const auto open = network.Lookup<decltype(&WlanOpenHandle)>("WlanOpenHandle");
  const auto list_interfaces = network.Lookup<decltype(&WlanEnumInterfaces)>("WlanEnumInterfaces");
  const auto release = network.Lookup<decltype(&WlanFreeMemory)>("WlanFreeMemory");
  const auto close = network.Lookup<decltype(&WlanCloseHandle)>("WlanCloseHandle");
  const auto first = bluetooth.Lookup<decltype(&BluetoothFindFirstRadio)>("BluetoothFindFirstRadio");
  const auto finish = bluetooth.Lookup<decltype(&BluetoothFindRadioClose)>("BluetoothFindRadioClose");
  EncodableMap result;
  HANDLE wlan = nullptr;
  DWORD version = 0;
  if (open && list_interfaces && release && close && open(2, nullptr, &version, &wlan) == ERROR_SUCCESS) {
    WLAN_INTERFACE_INFO_LIST* list = nullptr;
    if (list_interfaces(wlan, nullptr, &list) == ERROR_SUCCESS) {
      bool connected = false;
      for (DWORD i = 0; i < list->dwNumberOfItems; ++i) {
        if (list->InterfaceInfo[i].isState == wlan_interface_state_connected) {
          connected = true;
        }
      }
      if (list->dwNumberOfItems) result[EncodableValue("wifi")] = EncodableValue(connected);
      release(list);
    }
    close(wlan, nullptr);
  }
  BLUETOOTH_FIND_RADIO_PARAMS params{sizeof(BLUETOOTH_FIND_RADIO_PARAMS)};
  HANDLE radio = nullptr;
  if (!first || !finish) return result;
  const auto search = first(&params, &radio);
  if (search) {
    result[EncodableValue("bluetooth")] = EncodableValue(true);
    CloseHandle(radio);
    finish(search);
  } else if (GetLastError() == ERROR_NO_MORE_ITEMS) {
    result[EncodableValue("bluetooth")] = EncodableValue(false);
  }
  return result;
}

// Select an endpoint for volume control without changing the Windows default.
bool AudioDevices(const EncodableMap* edit, flutter::EncodableList& rows) {
  ComPtr<IMMDeviceEnumerator> devices;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&devices)))) return false;
  bool applied = !edit;
  for (const auto flow : {eRender, eCapture}) {
    ComPtr<IMMDeviceCollection> collection;
    UINT count = 0;
    if (FAILED(devices->EnumAudioEndpoints(flow, DEVICE_STATE_ACTIVE, &collection)) ||
        FAILED(collection->GetCount(&count))) continue;
    for (UINT i = 0; i < count; ++i) {
      ComPtr<IMMDevice> device;
      ComPtr<IAudioEndpointVolume> audio;
      ComPtr<IPropertyStore> properties;
      LPWSTR raw_id = nullptr;
      if (FAILED(collection->Item(i, &device)) ||
          FAILED(device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr,
                                  reinterpret_cast<void**>(audio.GetAddressOf()))) ||
          FAILED(device->OpenPropertyStore(STGM_READ, &properties)) ||
          FAILED(device->GetId(&raw_id))) continue;
      const EncodableValue id(Utf8FromUtf16(raw_id));
      CoTaskMemFree(raw_id);
      PROPVARIANT name{};
      properties->GetValue(PKEY_Device_FriendlyName, &name);
      std::string label = name.vt == VT_LPWSTR && name.pwszVal
                              ? Utf8FromUtf16(name.pwszVal) : "";
      PropVariantClear(&name);
      if (label.empty()) continue;
      if (edit && edit->count(EncodableValue("id")) &&
          std::get_if<std::string>(&edit->at(EncodableValue("id"))) &&
          std::get<std::string>(edit->at(EncodableValue("id"))) == std::get<std::string>(id)) {
        const auto level = edit->find(EncodableValue("volume"));
        const auto mute = edit->find(EncodableValue("mute"));
        if (level != edit->end()) {
          const auto* v = std::get_if<double>(&level->second);
          applied = v && *v >= 0.0 && *v <= 1.0 &&
              SUCCEEDED(audio->SetMasterVolumeLevelScalar(static_cast<float>(*v), nullptr));
        } else if (mute != edit->end()) {
          const auto* v = std::get_if<bool>(&mute->second);
          applied = v && SUCCEEDED(audio->SetMute(*v, nullptr));
        }
      }
      float volume = 0;
      BOOL muted = FALSE;
      if (FAILED(audio->GetMasterVolumeLevelScalar(&volume)) ||
          FAILED(audio->GetMute(&muted))) continue;
      rows.emplace_back(EncodableMap{
          {EncodableValue("id"), id},
          {EncodableValue("name"), EncodableValue(label)},
          {EncodableValue("input"), EncodableValue(flow == eCapture)},
          {EncodableValue("volume"), EncodableValue(static_cast<double>(volume))},
          {EncodableValue("muted"), EncodableValue(muted != FALSE)}});
    }
  }
  return applied;
}

// Only the platform thread owns Flutter replies. Workers receive copied
// arguments and signal completion by ID without retaining the Flutter engine.
struct Pending {
  std::unique_ptr<flutter::MethodResult<EncodableValue>> reply;
  std::future<EncodableValue> data;
};
std::map<WPARAM, Pending> pending;
WPARAM next_request = 0;

EncodableValue ReadDevices(bool wireless, const EncodableValue& argument) {
  if (wireless) return EncodableValue(Radios());
  const HRESULT initialized = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (FAILED(initialized)) return EncodableValue();
  flutter::EncodableList rows;
  const bool ok = AudioDevices(std::get_if<EncodableMap>(&argument), rows);
  CoUninitialize();
  return ok ? EncodableValue(rows) : EncodableValue();
}
}  // namespace

void FinishDeviceRequest(WPARAM id) {
  auto request = pending.extract(id);
  if (request.empty()) return;
  auto& job = request.mapped();
  try {
    const auto value = job.data.get();
    if (!value.IsNull()) {
      job.reply->Success(value);
      return;
    }
  } catch (const std::exception&) {}
  job.reply->Error("devices", "Device unavailable");
}

void CancelDeviceRequests() { pending.clear(); }

void RunWindowsTask(HWND window,
                    std::unique_ptr<flutter::MethodResult<EncodableValue>> result,
                    std::function<EncodableValue()> operation) {
  const auto id = ++next_request;
  std::packaged_task<EncodableValue()> task(std::move(operation));
  pending.emplace(id, Pending{std::move(result), task.get_future()});
  try {
    std::thread([window, id, work = std::move(task)]() mutable {
      work();
      PostMessageW(window, kDeviceReady, id, 0);
    }).detach();
  } catch (const std::system_error&) {
    pending.at(id).reply->Error("devices", "Worker unavailable");
    pending.erase(id);
  }
}

void RegisterSystemControls(flutter::BinaryMessenger* messenger, HWND window) {
  flutter::MethodChannel<EncodableValue> channel(
      messenger, "maprisma/settings/system",
      &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([window](const auto& call, auto result) {
    if (call.method_name() == "power") {
      result->Success(EncodableValue(HardwareStatus()));
      return;
    }
    if (call.method_name() == "devices" || call.method_name() == "radios") {
      const bool wireless = call.method_name() == "radios";
      const auto arg = call.arguments() ? *call.arguments() : EncodableValue();
      RunWindowsTask(window, std::move(result),
                     [wireless, arg] { return ReadDevices(wireless, arg); });
      return;
    }
    auto audio = DefaultOutput();
    const auto* arg = call.arguments();
    HRESULT status = E_INVALIDARG;
    if (call.method_name() == "snapshot") {
      status = S_OK;
    } else if (call.method_name() == "volume" && audio && arg) {
      const auto* value = std::get_if<double>(arg);
      if (value && *value >= 0.0 && *value <= 1.0) {
        status = audio->SetMasterVolumeLevelScalar(static_cast<float>(*value), nullptr);
      }
    } else if (call.method_name() == "mute" && audio && arg) {
      const auto* value = std::get_if<bool>(arg);
      if (value) status = audio->SetMute(*value, nullptr);
    } else if (call.method_name() != "volume" && call.method_name() != "mute") {
      result->NotImplemented();
      return;
    }
    if (FAILED(status)) {
      result->Error("audio", "Cannot change the default output");
      return;
    }
    result->Success(EncodableValue(Snapshot(audio.Get())));
  });
}

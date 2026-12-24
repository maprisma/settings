#include "system_controls.h"

#include <windows.h>
#include <mmdeviceapi.h>
#include <endpointvolume.h>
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
}  // namespace

void RegisterSystemControls(flutter::BinaryMessenger* messenger) {
  flutter::MethodChannel<EncodableValue> channel(
      messenger, "maprisma/settings/system",
      &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([](const auto& call, auto result) {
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

#pragma once
#include <windows.h>
#include <functional>
#include <memory>
#include <flutter/encodable_value.h>
#include <flutter/method_result.h>
#include <flutter/binary_messenger.h>

constexpr UINT kDeviceReady = WM_APP + 31;
void RegisterSystemControls(flutter::BinaryMessenger* messenger, HWND window);
void FinishDeviceRequest(WPARAM id);
void CancelDeviceRequests();

void RunWindowsTask(HWND window,
                    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result,
                    std::function<flutter::EncodableValue()> task);

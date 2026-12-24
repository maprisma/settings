#pragma once
#include <windows.h>
#include <flutter/binary_messenger.h>

constexpr UINT kDeviceReady = WM_APP + 31;
void RegisterSystemControls(flutter::BinaryMessenger* messenger, HWND window);
void FinishDeviceRequest(WPARAM id);
void CancelDeviceRequests();

#pragma once
#include <windows.h>
#include <flutter/binary_messenger.h>

constexpr UINT kUpdateNotice = WM_APP + 32;
void RegisterShellActions(flutter::BinaryMessenger* messenger, HWND window);
void ClearUpdateNotice(HWND window);
void HandleUpdateNotice(HWND window, WPARAM id, LPARAM event, flutter::BinaryMessenger* messenger);

#pragma once
#include <windows.h>
#include <flutter/binary_messenger.h>

void RegisterTray(flutter::BinaryMessenger* messenger, HWND window);
bool TrayMessage(HWND window, UINT message, WPARAM wparam, LPARAM lparam);
